#!/usr/bin/env python3
"""Publish the Nucleus CPU SoC repository to GitHub with pre-flight safety & About metadata sync."""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent

DEFAULT_ABOUT_DESCRIPTION = (
    "Nucleus: Industrial-grade single-chip 32-bit MS32 CPU SoC — 5-stage core, "
    "8-region MPU, 32-line CLIC, 11 peripherals, Wishbone B4/AXI4-Lite & Dual Tang Primer 25K HIL"
)

DEFAULT_TOPICS = (
    "cpu",
    "soc",
    "systemverilog",
    "fpga",
    "rtos",
    "tang-primer-25k",
    "gowin",
    "wishbone",
    "axi4-lite",
    "manuscript-32",
    "formal-verification",
    "open-source-hardware",
)

REQUIRED_GOVERNANCE = (
    "LICENSE",
    "NOTICE",
    ".gitignore",
    "README.md",
    "PROGRESS.md",
    "docs/ARCHITECTURE_TRM.md",
    "docs/REGISTER_REFERENCE.md",
    "docs/FPGA_BRINGUP_AND_HIL_GUIDE.md",
    "docs/VERIFICATION_AND_SIGNOFF.md",
)

REQUIRED_GITIGNORE_PATTERNS = (
    "obj_dir/",
    "impl/",
    "*.fs",
    "*.vcd",
    "*.vvp",
    "*.mi",
    "*.elf",
    "__pycache__/",
)

FORBIDDEN_UNIGNORED_EXTENSIONS = (".fs", ".vvp", ".vcd", ".mi", ".elf", ".pyc")


def run(
    cmd: list[str],
    *,
    capture: bool = False,
    check: bool = True,
    env: dict[str, str] | None = None,
) -> subprocess.CompletedProcess[str]:
    print("+", " ".join(cmd))
    return subprocess.run(
        cmd,
        cwd=ROOT,
        text=True,
        capture_output=capture,
        check=check,
        env=env,
    )


def ensure_command(name: str) -> None:
    if shutil.which(name) is None:
        raise SystemExit(f"Error: required tool '{name}' was not found in PATH.")


def check_governance_and_hygiene() -> None:
    for rel in REQUIRED_GOVERNANCE:
        path = ROOT / rel
        if not path.is_file() or path.stat().st_size == 0:
            raise SystemExit(f"Error: required file missing or empty: {rel}")

    gitignore_text = (ROOT / ".gitignore").read_text(encoding="utf-8")
    missing_patterns = [p for p in REQUIRED_GITIGNORE_PATTERNS if p not in gitignore_text]
    if missing_patterns:
        raise SystemExit(f"Error: .gitignore is missing required ignore rules: {missing_patterns}")

    pkg_path = ROOT / "rtl" / "include" / "ms32_isa_pkg.sv"
    if not pkg_path.is_file():
        raise SystemExit("Error: rtl/include/ms32_isa_pkg.sv is missing. Run `make sync` first.")
    pkg_text = pkg_path.read_text(encoding="utf-8")
    if re.search(r"MMIO_[A-Z0-9_]+\s+_BASE", pkg_text):
        raise SystemExit(
            "Error: malformed MMIO_* _BASE identifier found in rtl/include/ms32_isa_pkg.sv. Run `make sync`."
        )


def run_preflight_tests() -> None:
    print("Running Nucleus verification suite before upload...")
    run([sys.executable, "-m", "pytest", "-v"])


def _check_staged_paths(paths: list[str]) -> None:
    bad = [
        p
        for p in paths
        if p.endswith(FORBIDDEN_UNIGNORED_EXTENSIONS)
        or "/obj_dir/" in f"/{p}"
        or "/impl/" in f"/{p}"
        or p.startswith("build/")
    ]
    if bad:
        raise SystemExit(f"Error: build/binary artifacts would be tracked despite .gitignore: {bad}")


def dry_run_preview() -> None:
    if (ROOT / ".git").exists():
        res = run(["git", "add", "-n", "-A"], capture=True)
        lines = [ln.strip() for ln in res.stdout.splitlines() if ln.strip()]
        staged_paths = [ln[5:-1] for ln in lines if ln.startswith("add '") and ln.endswith("'")]
        tracked = [p for p in run(["git", "ls-files"], capture=True).stdout.splitlines() if p]
        _check_staged_paths(staged_paths + tracked)
        if lines:
            print(f"[dry-run] Verified .gitignore cleanly filters artifacts; {len(staged_paths)} file(s) would be staged:")
            for ln in lines[:40]:
                print(" ", ln)
            if len(lines) > 40:
                print(f"  ... ({len(lines) - 40} more files)")
        else:
            print("(Working tree clean; all 80+ non-ignored tracked files already committed cleanly)")
        return

    with tempfile.TemporaryDirectory() as tmp_git:
        tmp_path = Path(tmp_git) / "gitdir"
        env = dict(os.environ)
        env["GIT_DIR"] = str(tmp_path)
        env["GIT_WORK_TREE"] = str(ROOT)
        run(["git", "init", "-q"], env=env)
        res = run(["git", "add", "-n", "-A"], capture=True, env=env)
        lines = [ln.strip() for ln in res.stdout.splitlines() if ln.strip()]
        staged_paths = [ln[5:-1] for ln in lines if ln.startswith("add '") and ln.endswith("'")]
        _check_staged_paths(staged_paths)
        print(f"[dry-run] Verified .gitignore cleanly filters artifacts; {len(staged_paths)} source files would be staged:")
        for ln in lines[:40]:
            print(" ", ln)
        if len(lines) > 40:
            print(f"  ... ({len(lines) - 40} more files)")


def _fetch_gh_user_profile() -> dict[str, str]:
    """Fetch authenticated GitHub user profile (login, name, email) via `gh api user`."""
    if shutil.which("gh") is None:
        return {}
    res = run(
        ["gh", "api", "user", "--jq", "{login: .login, name: .name, id: .id, email: .email}"],
        capture=True,
        check=False,
    )
    if res.returncode != 0 or not res.stdout.strip():
        return {}
    try:
        data = json.loads(res.stdout)
    except json.JSONDecodeError:
        return {}

    login = (data.get("login") or "").strip()
    name = (data.get("name") or login).strip()
    email = (data.get("email") or "").strip()
    uid = data.get("id")

    if not email and login:
        email = f"{uid}+{login}@users.noreply.github.com" if uid else f"{login}@users.noreply.github.com"
    return {"login": login, "name": name, "email": email}


def ensure_git_repo(branch: str, git_name: str | None, git_email: str | None) -> None:
    if not (ROOT / ".git").exists():
        run(["git", "init", "-b", branch])
    else:
        cur = run(["git", "branch", "--show-current"], capture=True).stdout.strip()
        if cur != branch:
            has_head = run(["git", "rev-parse", "--verify", "HEAD"], capture=True, check=False).returncode == 0
            if has_head:
                run(["git", "checkout", "-B", branch])
            else:
                run(["git", "symbolic-ref", "HEAD", f"refs/heads/{branch}"])

    if git_name:
        run(["git", "config", "user.name", git_name])
    if git_email:
        run(["git", "config", "user.email", git_email])

    cur_name = run(["git", "config", "user.name"], capture=True, check=False).stdout.strip()
    cur_email = run(["git", "config", "user.email"], capture=True, check=False).stdout.strip()

    if not cur_name or not cur_email:
        gh_profile = _fetch_gh_user_profile()
        if not cur_name and gh_profile.get("name"):
            cur_name = gh_profile["name"]
            run(["git", "config", "user.name", cur_name])
        if not cur_email and gh_profile.get("email"):
            cur_email = gh_profile["email"]
            run(["git", "config", "user.email", cur_email])
        if cur_name and cur_email:
            print(f"Auto-configured local git identity from gh: {cur_name} <{cur_email}>")

    if not cur_name or not cur_email:
        raise SystemExit(
            "Error: git user.name and user.email could not be resolved automatically.\n"
            'Authenticate `gh auth login`, pass `--git-name "Your Name" --git-email "you@example.com"`, '
            "or run `git config --global user.name` / `user.email`."
        )


def stage_and_commit(message: str) -> None:
    run(["git", "add", "-A"])
    tracked = run(["git", "ls-files"], capture=True).stdout.splitlines()
    _check_staged_paths(tracked)
    status = run(["git", "status", "--porcelain"], capture=True).stdout.strip()
    if status:
        run(["git", "commit", "-m", message])
    else:
        print("Working tree clean; no new local changes to commit.")


def sync_github_about(target: str, resolved_owner: str | None, description: str, homepage: str | None, topics: list[str]) -> None:
    """Populate the GitHub repository About panel (description, website URL, and topic tags)."""
    hp = homepage or (f"https://github.com/{resolved_owner}/manuscript" if resolved_owner else "")
    cmd = ["gh", "repo", "edit", target, "--description", description]
    if hp:
        cmd.extend(["--homepage", hp])
    run(cmd)

    if topics:
        payload = json.dumps({"names": topics})
        print(f"+ gh api -X PUT repos/{target}/topics ({len(topics)} topics)")
        subprocess.run(
            ["gh", "api", "-X", "PUT", f"repos/{target}/topics", "--input", "-"],
            cwd=ROOT,
            input=payload,
            text=True,
            check=True,
        )


def push_with_gh(
    repo_name: str,
    owner: str | None,
    remote: str,
    branch: str,
    visibility: str,
    *,
    description: str,
    homepage: str | None,
    topics: list[str],
    update_about: bool,
    wait_ci: bool,
) -> None:
    ensure_command("gh")
    auth = run(["gh", "auth", "status"], check=False, capture=True)
    if auth.returncode != 0:
        raise SystemExit("Error: GitHub CLI is not authenticated. Run `gh auth login` and retry.")

    resolved_owner = owner
    if not resolved_owner:
        who = run(["gh", "api", "user", "-q", ".login"], check=False, capture=True)
        resolved_owner = who.stdout.strip() or None

    target = f"{resolved_owner}/{repo_name}" if resolved_owner else repo_name
    remotes = [r.strip() for r in run(["git", "remote"], capture=True).stdout.splitlines() if r.strip()]
    if remote in remotes:
        run(["git", "push", "-u", remote, branch])
    else:
        view = run(["gh", "repo", "view", target], check=False, capture=True)
        if view.returncode == 0:
            url = f"https://github.com/{target}.git"
            run(["git", "remote", "add", remote, url])
            run(["git", "push", "-u", remote, branch])
        else:
            run(
                [
                    "gh",
                    "repo",
                    "create",
                    target,
                    f"--{visibility}",
                    "--description",
                    description,
                    "--source=.",
                    f"--remote={remote}",
                    "--push",
                ]
            )

    if update_about:
        sync_github_about(target, resolved_owner, description, homepage, topics)

    if wait_ci:
        import time

        head_sha = run(["git", "rev-parse", "HEAD"], capture=True).stdout.strip()
        run_id = ""
        for _ in range(15):
            rid = run(
                [
                    "gh",
                    "run",
                    "list",
                    "--repo",
                    target,
                    "--commit",
                    head_sha,
                    "--limit",
                    "1",
                    "--json",
                    "databaseId",
                    "--jq",
                    ".[0].databaseId",
                ],
                capture=True,
                check=False,
            )
            run_id = rid.stdout.strip()
            if run_id:
                break
            time.sleep(2)
        if run_id:
            watch_res = run(["gh", "run", "watch", run_id, "--exit-status", "--repo", target], check=False)
            if watch_res.returncode != 0:
                raise SystemExit(f"Error: GitHub Actions workflow run {run_id} failed.")
        else:
            print("Note: GitHub Actions workflow run not yet listed; check GitHub Actions tab.")


def main() -> int:
    parser = argparse.ArgumentParser(description="Pre-flight verify and push Nucleus CPU SoC to GitHub.")
    parser.add_argument("-m", "--message", default="Nucleus MS32 CPU SoC update", help="Git commit message")
    parser.add_argument("--branch", default="main", help="Git branch name (default: main)")
    parser.add_argument("--remote", default="origin", help="Git remote name (default: origin)")
    parser.add_argument("--owner", default=None, help="GitHub username or organization (optional)")
    parser.add_argument("--repo", default="nucleus", help="GitHub repository name (default: nucleus)")
    parser.add_argument(
        "--visibility",
        choices=("public", "private"),
        default="public",
        help="GitHub repository visibility when creating a new repo (default: public)",
    )
    parser.add_argument("--description", default=DEFAULT_ABOUT_DESCRIPTION, help="GitHub repository About description")
    parser.add_argument("--homepage", default=None, help="GitHub repository About homepage URL")
    parser.add_argument("--topics", default=",".join(DEFAULT_TOPICS), help="Comma-separated GitHub topic tags")
    parser.add_argument("--no-about", action="store_true", help="Skip updating GitHub About metadata")
    parser.add_argument("--wait-ci", action="store_true", help="Watch latest GitHub Actions workflow after push")
    parser.add_argument("--git-name", default=None, help="Optional git user.name override for this repo")
    parser.add_argument("--git-email", default=None, help="Optional git user.email override for this repo")
    parser.add_argument("--skip-tests", action="store_true", help="Skip running pytest pre-flight gate")
    parser.add_argument("--dry-run", action="store_true", help="Validate governance, tests, and .gitignore without committing or pushing")
    args = parser.parse_args()

    ensure_command("git")
    check_governance_and_hygiene()
    if not args.skip_tests:
        run_preflight_tests()

    if args.dry_run:
        dry_run_preview()
        print("Dry run complete; repository not committed or pushed.")
        return 0

    topic_list = [t.strip().lower() for t in args.topics.split(",") if t.strip()]
    ensure_git_repo(args.branch, args.git_name, args.git_email)
    stage_and_commit(args.message)
    push_with_gh(
        args.repo,
        args.owner,
        args.remote,
        args.branch,
        args.visibility,
        description=args.description,
        homepage=args.homepage,
        topics=topic_list,
        update_about=not args.no_about,
        wait_ci=args.wait_ci,
    )
    print(f"Successfully published Nucleus SoC to GitHub ({args.repo} / {args.branch}).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
