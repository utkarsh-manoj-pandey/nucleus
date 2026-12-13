// =============================================================================
// Nucleus 32-bit CPU SoC - Verilator C++ Simulation & Differential Cosim Driver
// Generates CommitRecord JSONL compatible with `python3 -m manuscript cosim`
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

#include "Vtb_nucleus_soc.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <string>

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    auto* top = new Vtb_nucleus_soc;

    while (!Verilated::gotFinish()) {
        top->eval();
        if (Verilated::eventsPending()) {
            Verilated::time(top->nextTimeSlot());
        } else {
            break;
        }
    }

    top->final();
    delete top;
    return 0;
}
