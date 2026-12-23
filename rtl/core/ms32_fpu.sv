// =============================================================================
// Nucleus 32-bit CPU SoC - Optional IEEE-754 Single-Precision FPU (Ext F)
// Parameterized by ENABLE_FPU: zero area when ENABLE_FPU=0 (MS32IMAB_Zfx)
// Implements all 22 F instructions + 32x32 FPR file + FCSR sticky flags
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef MS32_FPU_SV
`define MS32_FPU_SV

module ms32_fpu #(
  parameter bit ENABLE_FPU = 1'b0
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  // EX stage FPU request
  input  logic        req_valid_i,
  input  logic        mem_stall_i,
  input  logic        kill_i,
  input  logic [10:0] funct11_i,
  input  logic [4:0]  fs1_addr_i,
  input  logic [4:0]  fs2_addr_i,
  input  logic [31:0] gpr_a_i,
  input  logic [2:0]  rm_i,

  // FPR read port for FSW (ID/EX) and WB write port (FLW or FPU ops)
  output logic [31:0] fs1_data_o,
  output logic [31:0] fs2_data_o,
  input  logic        mem_fpr_we_i,     // result of the previous instruction, still in MEM
  input  logic [4:0]  mem_fpr_waddr_i,
  input  logic [31:0] mem_fpr_wdata_i,
  input  logic        wb_fpr_we_i,
  input  logic [4:0]  wb_fpr_waddr_i,
  input  logic [31:0] wb_fpr_wdata_i,

  // Outputs to EX/MEM
  output logic        busy_o,
  output logic [31:0] gpr_result_o,
  output logic [31:0] fpr_result_o,
  output logic [4:0]  fflags_o      // {NV, DZ, OF, UF, NX}
);
  import ms32_isa_pkg::*;

  localparam logic [31:0] QNAN_F32 = 32'h7FC0_0000;

  generate
    if (!ENABLE_FPU) begin : g_no_fpu
      wire _unused_clk   = clk_i;
      wire _unused_rst   = rst_ni;
      wire _unused_req   = req_valid_i | mem_stall_i | kill_i | wb_fpr_we_i | mem_fpr_we_i;
      wire _unused_addrs = (|funct11_i) | (|fs1_addr_i) | (|fs2_addr_i) | (|wb_fpr_waddr_i) | (|mem_fpr_waddr_i);
      wire _unused_data  = (|gpr_a_i) | (|rm_i) | (|wb_fpr_wdata_i) | (|mem_fpr_wdata_i);
      assign fs1_data_o   = 32'h0000_0000;
      assign fs2_data_o   = 32'h0000_0000;
      assign busy_o       = 1'b0;
      assign gpr_result_o = 32'h0000_0000;
      assign fpr_result_o = 32'h0000_0000;
      assign fflags_o     = 5'b00000;
    end else begin : g_fpu_enabled
      // ---- 32 x 32-bit Floating-Point Register File ----
      (* ram_style = "distributed", syn_ramstyle = "distributed_ram" *)
      logic [31:0] fpr_mem [0:31];

`ifndef SYNTHESIS
      initial begin
        for (int idx = 0; idx < 32; idx++) begin
          fpr_mem[idx] = 32'h0000_0000;
        end
      end
`endif

      always_ff @(posedge clk_i) begin
        if (wb_fpr_we_i) begin
          fpr_mem[wb_fpr_waddr_i] <= wb_fpr_wdata_i;
        end
      end

      assign fs1_data_o = (mem_fpr_we_i && (mem_fpr_waddr_i == fs1_addr_i)) ? mem_fpr_wdata_i :
                          (wb_fpr_we_i && (wb_fpr_waddr_i == fs1_addr_i))   ? wb_fpr_wdata_i  :
                          fpr_mem[fs1_addr_i];
      assign fs2_data_o = (mem_fpr_we_i && (mem_fpr_waddr_i == fs2_addr_i)) ? mem_fpr_wdata_i :
                          (wb_fpr_we_i && (wb_fpr_waddr_i == fs2_addr_i))   ? wb_fpr_wdata_i  :
                          fpr_mem[fs2_addr_i];

      wire [31:0] fa = fs1_data_o;
      wire [31:0] fb = fs2_data_o;

      // ---- Unpack IEEE-754 Fields ----
      wire        sa = fa[31];
      wire [7:0]  ea = fa[30:23];
      wire [22:0] ma = fa[22:0];
      wire        sb = fb[31];
      wire [7:0]  eb = fb[30:23];
      wire [22:0] mb = fb[22:0];

      wire a_zero = (ea == 8'h00) && (ma == 23'd0);
      wire b_zero = (eb == 8'h00) && (mb == 23'd0);
      wire a_inf  = (ea == 8'hFF) && (ma == 23'd0);
      wire b_inf  = (eb == 8'hFF) && (mb == 23'd0);
      wire a_nan  = (ea == 8'hFF) && (ma != 23'd0);
      wire b_nan  = (eb == 8'hFF) && (mb != 23'd0);
      wire a_sub  = (ea == 8'h00) && (ma != 23'd0);
      wire a_snan = a_nan && !ma[22];
      wire b_snan = b_nan && !mb[22];
      wire [4:0] snan_flg = {a_snan || b_snan, 4'b0000};     // a signalling NaN operand raises NV

      // Significands with the leading 1 always in bit 23 (subnormals shifted up, exponent
      // adjusted), so products, quotients and roots keep full precision for every input
      function automatic logic [4:0] fn_lzc24(input logic [23:0] m);
        fn_lzc24 = 5'd0;
        for (int k = 0; k < 24; k++) if (m[k]) fn_lzc24 = 5'(23 - k);
      endfunction
      wire [4:0]  na_lz = (ea == 8'd0) ? fn_lzc24({1'b0, ma}) : 5'd0;
      wire [4:0]  nb_lz = (eb == 8'd0) ? fn_lzc24({1'b0, mb}) : 5'd0;
      wire [23:0] na_w  = {ea != 8'd0, ma} << na_lz;
      wire [23:0] nb_w  = {eb != 8'd0, mb} << nb_lz;
      wire signed [9:0] ea_w = ((ea == 8'd0) ? 10'sd1 : $signed({2'b00, ea})) - $signed({5'd0, na_lz});
      wire signed [9:0] eb_w = ((eb == 8'd0) ? 10'sd1 : $signed({2'b00, eb})) - $signed({5'd0, nb_lz});

      wire both_zero = a_zero && b_zero;
      wire [30:0] mag_a = fa[30:0];
      wire [30:0] mag_b = fb[30:0];
      wire a_lt_b_no_nan = both_zero ? 1'b0 :
                           (sa != sb) ? sa :
                           sa ? (mag_a > mag_b) : (mag_a < mag_b);
      wire a_eq_b_no_nan = both_zero || (fa == fb);

      // ---- Normalize the 28-bit mantissa (bit 26 = 1.xxx, [25:3] = frac, [2:0] = GRS) and
      //      round it. rm: 0 RNE, 1 RTZ, 2 RDN, 3 RUP, 4 RMM (reserved values act as RNE).
      //      Underflow is detected before rounding ----
      function automatic void fn_pack_f32(
        input  logic        sign_in,
        input  logic signed [9:0] exp_in,
        input  logic [27:0] mant_in,
        input  logic        sticky_extra,
        input  logic [2:0]  rm_in,
        output logic [31:0] f32_out,
        output logic [4:0]  flags_out
      );
        logic [27:0] m;
        logic signed [9:0] e;
        logic        stky_loc;
        logic [4:0]  lzc;
        logic [9:0]  sh;
        logic        guard, round_b, sticky, round_up, tiny;
        logic [24:0] rounded;
        logic [7:0]  exp_f;
        int          k, s;
        begin
          flags_out = 5'b00000;
          m         = mant_in;
          e         = exp_in;
          stky_loc  = sticky_extra;

          if (m == 28'd0) begin
            f32_out = {sign_in, 31'd0};
          end else begin
            if (m[27]) begin
              stky_loc = stky_loc | m[0];
              m = {1'b0, m[27:1]};
              e = e + 10'sd1;
            end else begin
              lzc = 5'd27;
              for (k = 0; k <= 26; k++) begin
                if (m[k]) begin
                  lzc = 5'(26 - k);
                end
              end
              if ((lzc != 5'd0) && (e > 10'sd1)) begin
                if ((e - $signed({5'd0, lzc})) >= 10'sd1) begin
                  m = m << lzc;
                  e = e - $signed({5'd0, lzc});
                end else begin
                  m = m << (e - 10'sd1);
                  e = 10'sd1;
                end
              end
            end

            if (e <= 10'sd0) begin
              sh = 10'sd1 - e;
              if (sh >= 10'd28) begin
                stky_loc = stky_loc | (m != 28'd0);
                m = 28'd0;
              end else begin
                for (s = 0; s < 28; s++) begin
                  if (s[9:0] < sh) begin
                    stky_loc = stky_loc | m[0];
                    m = {1'b0, m[27:1]};
                  end
                end
              end
              e = 10'sd0;
            end

            tiny    = !m[26];
            guard   = m[2];
            round_b = m[1];
            sticky  = m[0] | stky_loc;
            if (guard || round_b || sticky) begin
              flags_out[0] = 1'b1; // NX
            end

            case (rm_in)
              3'd1:    round_up = 1'b0;
              3'd2:    round_up = sign_in && (guard || round_b || sticky);
              3'd3:    round_up = !sign_in && (guard || round_b || sticky);
              3'd4:    round_up = guard;
              default: round_up = guard && (round_b || sticky || m[3]);
            endcase
            flags_out[1] = tiny && flags_out[0];   // UF
            rounded  = {1'b0, m[26:3]} + {24'd0, round_up};
            if (rounded[24]) begin
              rounded = {1'b0, rounded[24:1]};
              e = e + 10'sd1;
            end

            if (e >= 10'sd255) begin
              // Rounding toward zero (or away from the infinity's side) stops at the largest number
              if ((rm_in == 3'd1) || ((rm_in == 3'd2) && !sign_in) || ((rm_in == 3'd3) && sign_in))
                f32_out    = {sign_in, 8'hFE, 23'h7F_FFFF};
              else
                f32_out    = {sign_in, 8'hFF, 23'd0};
              flags_out[2] = 1'b1; // OF
              flags_out[0] = 1'b1; // NX
            end else if (!rounded[23]) begin
              f32_out = {sign_in, 8'h00, rounded[22:0]};
            end else begin
              exp_f   = (e == 10'sd0) ? 8'd1 : e[7:0];
              f32_out = {sign_in, exp_f, rounded[22:0]};
            end
          end
        end
      endfunction

      // ---- Single-Cycle Combinational Operations ----
      logic [31:0] comb_gpr;
      logic [31:0] comb_fpr;
      logic [4:0]  comb_flags;
      logic [9:0]  fclass_mask;

      always_comb begin
        fclass_mask = 10'd0;
        if (a_inf && sa)                              fclass_mask[0] = 1'b1;
        else if (!a_nan && !a_zero && !a_sub && sa)   fclass_mask[1] = 1'b1;
        else if (a_sub && sa)                         fclass_mask[2] = 1'b1;
        else if (a_zero && sa)                        fclass_mask[3] = 1'b1;
        else if (a_zero && !sa)                       fclass_mask[4] = 1'b1;
        else if (a_sub && !sa)                        fclass_mask[5] = 1'b1;
        else if (a_inf && !sa)                        fclass_mask[7] = 1'b1;
        else if (!a_nan && !a_zero && !a_sub && !sa)  fclass_mask[6] = 1'b1;
        else if (a_nan && !ma[22])                    fclass_mask[8] = 1'b1;
        else if (a_nan && ma[22])                     fclass_mask[9] = 1'b1;

        comb_gpr   = 32'd0;
        comb_fpr   = 32'd0;
        comb_flags = 5'd0;

        case (funct11_i)
          F11_FSGNJ_S:  comb_fpr = {sb, fa[30:0]};
          F11_FSGNJN_S: comb_fpr = {~sb, fa[30:0]};
          F11_FSGNJX_S: comb_fpr = {sa ^ sb, fa[30:0]};
          F11_FMV_X_W:  comb_gpr = fa;
          F11_FMV_W_X:  comb_fpr = gpr_a_i;
          F11_FCLASS_S: comb_gpr = {22'd0, fclass_mask};
          F11_FEQ_S: begin
            comb_gpr   = {31'd0, (!a_nan && !b_nan && a_eq_b_no_nan)};
            comb_flags = snan_flg;
          end
          F11_FLT_S: begin
            comb_gpr   = {31'd0, (!a_nan && !b_nan && a_lt_b_no_nan)};
            comb_flags = {a_nan || b_nan, 4'b0000};
          end
          F11_FLE_S: begin
            comb_gpr   = {31'd0, (!a_nan && !b_nan && (a_lt_b_no_nan || a_eq_b_no_nan))};
            comb_flags = {a_nan || b_nan, 4'b0000};
          end
          F11_FMIN_S: begin
            comb_flags = snan_flg;
            if (a_nan && b_nan) comb_fpr = QNAN_F32;
            else if (a_nan)     comb_fpr = fb;
            else if (b_nan)     comb_fpr = fa;
            else if (both_zero) comb_fpr = (sa || sb) ? 32'h8000_0000 : 32'h0000_0000;
            else                comb_fpr = a_lt_b_no_nan ? fa : fb;
          end
          F11_FMAX_S: begin
            comb_flags = snan_flg;
            if (a_nan && b_nan) comb_fpr = QNAN_F32;
            else if (a_nan)     comb_fpr = fb;
            else if (b_nan)     comb_fpr = fa;
            else if (both_zero) comb_fpr = (sa && sb) ? 32'h8000_0000 : 32'h0000_0000;
            else                comb_fpr = a_lt_b_no_nan ? fb : fa;
          end
          default: ;
        endcase
      end

      // ---- 2-Cycle Add/Sub/Mul/Convert & Iterative Div/Sqrt ----
      wire is_fadd_sub = (funct11_i == F11_FADD_S) || (funct11_i == F11_FSUB_S);
      wire is_fmul     = (funct11_i == F11_FMUL_S);
      wire is_fcvt     = (funct11_i == F11_FCVT_W_S)  || (funct11_i == F11_FCVT_WU_S) ||
                         (funct11_i == F11_FCVT_S_W)  || (funct11_i == F11_FCVT_S_WU);
      wire is_fdiv     = (funct11_i == F11_FDIV_S);
      wire is_fsqrt    = (funct11_i == F11_FSQRT_S);
      wire is_2c_fop   = is_fadd_sub || is_fmul || is_fcvt;
      wire is_iter_fop = is_fdiv || is_fsqrt;

      logic [31:0] addsub_res, mul_res, cvt_fpr_res, cvt_gpr_res;
      logic [4:0]  addsub_flg, mul_flg, cvt_flg;

      // FADD / FSUB combinational kernel
      logic        add_eff_sb, add_res_sign, add_a_gt_b, add_stky;
      logic [23:0] add_ma24, add_mb24;
      logic signed [9:0] add_ea_eff, add_eb_eff, add_e_big, add_diff;
      logic [27:0] add_big_m, add_sml_m, add_sum_m;
      int          add_s;

      always_comb begin
        add_eff_sb = sb ^ (funct11_i == F11_FSUB_S);
        addsub_res = QNAN_F32;
        addsub_flg = 5'd0;
        add_ma24   = (ea == 8'd0) ? {1'b0, ma} : {1'b1, ma};
        add_mb24   = (eb == 8'd0) ? {1'b0, mb} : {1'b1, mb};
        add_ea_eff = (ea == 8'd0) ? 10'sd1 : $signed({2'b00, ea});
        add_eb_eff = (eb == 8'd0) ? 10'sd1 : $signed({2'b00, eb});
        add_a_gt_b = (add_ea_eff > add_eb_eff) || ((add_ea_eff == add_eb_eff) && (add_ma24 >= add_mb24));
        add_res_sign = add_a_gt_b ? sa : add_eff_sb;
        add_e_big    = add_a_gt_b ? add_ea_eff : add_eb_eff;
        add_diff     = add_a_gt_b ? (add_ea_eff - add_eb_eff) : (add_eb_eff - add_ea_eff);
        add_big_m    = {1'b0, (add_a_gt_b ? add_ma24 : add_mb24), 3'b000};
        add_sml_m    = {1'b0, (add_a_gt_b ? add_mb24 : add_ma24), 3'b000};
        add_stky     = 1'b0;
        add_sum_m    = 28'd0;

        if (a_nan || b_nan) begin
          addsub_res = QNAN_F32;
          addsub_flg = snan_flg;
        end else if (a_inf && b_inf) begin
          if (sa != add_eff_sb) begin
            addsub_res = QNAN_F32;
            addsub_flg = 5'b10000;
          end else begin
            addsub_res = {sa, 8'hFF, 23'd0};
          end
        end else if (a_inf) begin
          addsub_res = fa;
        end else if (b_inf) begin
          addsub_res = {add_eff_sb, 8'hFF, 23'd0};
        end else if (a_zero && b_zero) begin
          addsub_res = {(sa == add_eff_sb) ? sa : (rm_i == 3'd2), 31'd0};
        end else if ((sa != add_eff_sb) && (mag_a == mag_b)) begin
          addsub_res = {(rm_i == 3'd2), 31'd0};            // x - x is +0, or -0 when rounding down
        end else begin
          if (add_diff >= 10'sd28) begin
            add_stky  = (add_sml_m != 28'd0);
            add_sml_m = 28'd0;
          end else begin
            for (add_s = 0; add_s < 28; add_s++) begin
              if (add_s[9:0] < add_diff) begin
                add_stky  = add_stky | add_sml_m[0];
                add_sml_m = {1'b0, add_sml_m[27:1]};
              end
            end
          end
          if (sa == add_eff_sb) begin
            add_sum_m = add_big_m + add_sml_m;
          end else begin
            add_sum_m = add_big_m - add_sml_m;
            if (add_stky && (add_sum_m != 28'd0)) begin
              add_sum_m = add_sum_m - 28'd1;
            end
          end
          fn_pack_f32(add_res_sign, add_e_big, add_sum_m, add_stky, rm_i, addsub_res, addsub_flg);
        end
      end

      // FMUL combinational kernel
      logic        mul_sign, mul_stky;
      logic signed [9:0] mul_esum;
      logic [47:0] mul_prod48;
      logic [27:0] mul_m28;

      always_comb begin
        mul_sign   = sa ^ sb;
        mul_res    = QNAN_F32;
        mul_flg    = 5'd0;
        mul_esum   = ea_w + eb_w - 10'sd127;
        mul_prod48 = na_w * nb_w;
        mul_m28    = 28'd0;
        mul_stky   = 1'b0;

        if (a_nan || b_nan) begin
          mul_res = QNAN_F32;
          mul_flg = snan_flg;
        end else if ((a_inf && b_zero) || (b_inf && a_zero)) begin
          mul_res = QNAN_F32;
          mul_flg = 5'b10000;
        end else if (a_inf || b_inf) begin
          mul_res = {mul_sign, 8'hFF, 23'd0};
        end else if (a_zero || b_zero) begin
          mul_res = {mul_sign, 31'd0};
        end else begin
          if (mul_prod48[47]) begin
            mul_m28  = {1'b0, mul_prod48[47:21]};
            mul_stky = (mul_prod48[20:0] != 21'd0);
            mul_esum = mul_esum + 10'sd1;
          end else begin
            mul_m28  = {1'b0, mul_prod48[46:20]};
            mul_stky = (mul_prod48[19:0] != 20'd0);
          end
          fn_pack_f32(mul_sign, mul_esum, mul_m28, mul_stky, rm_i, mul_res, mul_flg);
        end
      end

      // FCVT combinational kernel
      logic        cvt_is_unsigned, cvt_lost, cvt_neg;
      logic signed [8:0] cvt_exp_unb;
      logic [31:0] cvt_mfull, cvt_mag_int, cvt_abs_i, cvt_norm_i;
      logic [4:0]  cvt_rsh, cvt_lzc;
      logic signed [9:0] cvt_eout;
      logic [27:0] cvt_m28;
      int          cvt_k;

      always_comb begin
        cvt_fpr_res     = 32'd0;
        cvt_gpr_res     = 32'd0;
        cvt_flg         = 5'd0;
        cvt_is_unsigned = (funct11_i == F11_FCVT_WU_S) || (funct11_i == F11_FCVT_S_WU);
        cvt_exp_unb     = $signed({1'b0, ea}) - 9'sd127;
        cvt_mfull       = {1'b1, ma, 8'd0};
        cvt_lost        = 1'b0;
        cvt_mag_int     = 32'd0;
        cvt_rsh         = 5'd0;
        cvt_neg         = !cvt_is_unsigned && gpr_a_i[31];
        cvt_abs_i       = cvt_neg ? (32'd0 - gpr_a_i) : gpr_a_i;
        cvt_lzc         = 5'd0;
        cvt_norm_i      = 32'd0;
        cvt_eout        = 10'sd0;
        cvt_m28         = 28'd0;

        if ((funct11_i == F11_FCVT_W_S) || (funct11_i == F11_FCVT_WU_S)) begin
          if (a_nan || a_inf) begin
            cvt_flg[4] = 1'b1;
            if (cvt_is_unsigned) begin
              cvt_gpr_res = (sa && !a_nan) ? 32'd0 : 32'hFFFF_FFFF;
            end else begin
              cvt_gpr_res = (sa && !a_nan) ? 32'h8000_0000 : 32'h7FFF_FFFF;
            end
          end else if (cvt_exp_unb < 9'sd0) begin
            cvt_gpr_res = 32'd0;
            cvt_flg[0]  = !a_zero;
          end else if (cvt_is_unsigned) begin
            if (sa) begin
              cvt_gpr_res = 32'd0;
              cvt_flg[4]  = 1'b1;
            end else if (cvt_exp_unb >= 9'sd32) begin
              cvt_gpr_res = 32'hFFFF_FFFF;
              cvt_flg[4]  = 1'b1;
            end else begin
              cvt_rsh     = 5'(31 - cvt_exp_unb[4:0]);
              cvt_mag_int = cvt_mfull >> cvt_rsh;
              cvt_lost    = (cvt_rsh != 5'd0) && ((cvt_mfull << (6'd32 - {1'b0, cvt_rsh})) != 32'd0);
              cvt_gpr_res = cvt_mag_int;
              cvt_flg[0]  = cvt_lost;
            end
          end else begin
            if (cvt_exp_unb >= 9'sd31) begin
              cvt_flg[4]  = !(fa == 32'hCF00_0000);        // -2^31 itself is in range
              cvt_gpr_res = sa ? 32'h8000_0000 : 32'h7FFF_FFFF;
            end else begin
              cvt_rsh     = 5'(31 - cvt_exp_unb[4:0]);
              cvt_mag_int = cvt_mfull >> cvt_rsh;
              cvt_lost    = (cvt_rsh != 5'd0) && ((cvt_mfull << (6'd32 - {1'b0, cvt_rsh})) != 32'd0);
              cvt_gpr_res = sa ? (32'd0 - cvt_mag_int) : cvt_mag_int;
              cvt_flg[0]  = cvt_lost;
            end
          end
        end else if ((funct11_i == F11_FCVT_S_W) || (funct11_i == F11_FCVT_S_WU)) begin
          if (cvt_abs_i == 32'd0) begin
            cvt_fpr_res = 32'd0;
          end else begin
            cvt_lzc = 5'd31;
            for (cvt_k = 0; cvt_k < 32; cvt_k++) begin
              if (cvt_abs_i[cvt_k]) begin
                cvt_lzc = 5'(31 - cvt_k);
              end
            end
            cvt_norm_i = cvt_abs_i << cvt_lzc;
            cvt_eout   = 10'sd127 + (10'sd31 - $signed({5'd0, cvt_lzc}));
            cvt_m28    = {1'b0, cvt_norm_i[31:5]};
            fn_pack_f32(cvt_neg, cvt_eout, cvt_m28, (cvt_norm_i[4:0] != 5'd0), rm_i, cvt_fpr_res, cvt_flg);
          end
        end
      end

      // ---- Multi-cycle FSM for 2c + Iterative Div/Sqrt ----
      typedef enum logic [1:0] {
        FPU_IDLE = 2'd0,
        FPU_2C   = 2'd1,
        FPU_ITER = 2'd2,
        FPU_DONE = 2'd3
      } fpu_state_t;

      fpu_state_t  fstate_q;
      logic [10:0] f11_q;
      logic [2:0]  rm_q;
      logic [4:0]  iter_cnt_q;
      logic [31:0] res_fpr_q, res_gpr_q;
      logic [4:0]  res_flg_q;

      logic        iter_sign_q;
      logic signed [9:0] iter_exp_q;
      logic [27:0] div_rem_q, div_den_q, div_quot_q;
      logic [28:0] sqrt_rad_q, sqrt_root_q, sqrt_rem_q;

      wire signed [9:0] e_unb_w = ea_w - 10'sd127;

      // Iterative step combinational signals
      wire        div_ge      = (div_rem_q >= div_den_q);
      wire [27:0] div_next_r  = div_ge ? (div_rem_q - div_den_q) : div_rem_q;
      wire [27:0] div_next_q  = {div_quot_q[26:0], div_ge};
      logic [31:0] div_pk_f;
      logic [4:0]  div_pk_flg;

      wire [28:0] sqrt_trial_rem = {sqrt_rem_q[26:0], sqrt_rad_q[28:27]};
      wire [28:0] sqrt_trial_sub = {sqrt_root_q[26:0], 2'b01};
      wire        sqrt_ge        = (sqrt_trial_rem >= sqrt_trial_sub);
      wire [28:0] sqrt_next_rem  = sqrt_ge ? (sqrt_trial_rem - sqrt_trial_sub) : sqrt_trial_rem;
      logic [31:0] sqrt_pk_f;
      logic [4:0]  sqrt_pk_flg;

      always_comb begin
        fn_pack_f32(iter_sign_q, iter_exp_q, div_next_q, (div_next_r != 28'd0), rm_q, div_pk_f, div_pk_flg);
        fn_pack_f32(1'b0, iter_exp_q, {1'b0, sqrt_root_q[25:0], sqrt_ge}, (sqrt_next_rem != 29'd0), rm_q, sqrt_pk_f, sqrt_pk_flg);
      end

      always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
          fstate_q    <= FPU_IDLE;
          f11_q       <= 11'd0;
          rm_q        <= 3'd0;
          iter_cnt_q  <= 5'd0;
          res_fpr_q   <= 32'd0;
          res_gpr_q   <= 32'd0;
          res_flg_q   <= 5'd0;
          iter_sign_q <= 1'b0;
          iter_exp_q  <= 10'sd0;
          div_rem_q   <= 28'd0;
          div_den_q   <= 28'd0;
          div_quot_q  <= 28'd0;
          sqrt_rad_q  <= 29'd0;
          sqrt_root_q <= 29'd0;
          sqrt_rem_q  <= 29'd0;
        end else if (kill_i) begin
          fstate_q <= FPU_IDLE;
        end else begin
          case (fstate_q)
            FPU_IDLE: begin
              if (req_valid_i && is_2c_fop) begin
                fstate_q <= FPU_2C;
                f11_q    <= funct11_i;
                if (is_fadd_sub) begin
                  res_fpr_q <= addsub_res;
                  res_flg_q <= addsub_flg;
                end else if (is_fmul) begin
                  res_fpr_q <= mul_res;
                  res_flg_q <= mul_flg;
                end else begin
                  res_fpr_q <= cvt_fpr_res;
                  res_gpr_q <= cvt_gpr_res;
                  res_flg_q <= cvt_flg;
                end
              end else if (req_valid_i && is_iter_fop) begin
                f11_q <= funct11_i;
                rm_q  <= rm_i;
                if (is_fdiv) begin
                  if (a_nan || b_nan) begin
                    fstate_q  <= FPU_DONE;
                    res_fpr_q <= QNAN_F32;
                    res_flg_q <= snan_flg;
                  end else if (b_zero) begin
                    fstate_q  <= FPU_DONE;
                    res_fpr_q <= a_zero ? QNAN_F32 : {sa ^ sb, 8'hFF, 23'd0};
                    res_flg_q <= a_zero ? 5'b10000 : a_inf ? 5'b00000 : 5'b01000;
                  end else if (a_inf && b_inf) begin
                    fstate_q  <= FPU_DONE;
                    res_fpr_q <= QNAN_F32;
                    res_flg_q <= 5'b10000;
                  end else if (a_inf) begin
                    fstate_q  <= FPU_DONE;
                    res_fpr_q <= {sa ^ sb, 8'hFF, 23'd0};
                    res_flg_q <= 5'd0;
                  end else if (b_inf || a_zero) begin
                    fstate_q  <= FPU_DONE;
                    res_fpr_q <= {sa ^ sb, 31'd0};
                    res_flg_q <= 5'd0;
                  end else begin
                    iter_sign_q <= sa ^ sb;
                    iter_exp_q  <= ea_w - eb_w + 10'sd127;
                    div_rem_q   <= {4'd0, na_w};
                    div_den_q   <= {4'd0, nb_w};
                    div_quot_q  <= 28'd0;
                    iter_cnt_q  <= 5'd26;
                    fstate_q    <= FPU_ITER;
                  end
                end else begin
                  if (a_nan) begin
                    fstate_q  <= FPU_DONE;
                    res_fpr_q <= QNAN_F32;
                    res_flg_q <= {a_snan, 4'b0000};
                  end else if (a_zero || (a_inf && !sa)) begin
                    fstate_q  <= FPU_DONE;
                    res_fpr_q <= fa;
                    res_flg_q <= 5'd0;
                  end else if (sa) begin
                    fstate_q  <= FPU_DONE;
                    res_fpr_q <= QNAN_F32;
                    res_flg_q <= 5'b10000;
                  end else begin
                    iter_sign_q <= 1'b0;
                    iter_exp_q  <= (e_unb_w >>> 1) + 10'sd127;
                    sqrt_rad_q  <= e_unb_w[0] ? {na_w, 5'd0} : {1'b0, na_w, 4'd0};   // integer part in [28:27]
                    sqrt_root_q <= 29'd0;
                    sqrt_rem_q  <= 29'd0;
                    iter_cnt_q  <= 5'd26;
                    fstate_q    <= FPU_ITER;
                  end
                end
              end
            end

            FPU_2C: begin
              if (!mem_stall_i) begin
                fstate_q <= FPU_IDLE;
              end
            end

            FPU_ITER: begin
              if (f11_q == F11_FDIV_S) begin
                div_quot_q <= div_next_q;
                div_rem_q  <= {div_next_r[26:0], 1'b0};
                if (iter_cnt_q == 5'd0) begin
                  res_fpr_q <= div_pk_f;
                  res_flg_q <= div_pk_flg;
                  fstate_q  <= FPU_DONE;
                end else begin
                  iter_cnt_q <= iter_cnt_q - 5'd1;
                end
              end else begin
                sqrt_rem_q  <= sqrt_next_rem;
                sqrt_root_q <= {sqrt_root_q[27:0], sqrt_ge};
                sqrt_rad_q  <= {sqrt_rad_q[26:0], 2'b00};
                if (iter_cnt_q == 5'd0) begin
                  res_fpr_q <= sqrt_pk_f;
                  res_flg_q <= sqrt_pk_flg;
                  fstate_q  <= FPU_DONE;
                end else begin
                  iter_cnt_q <= iter_cnt_q - 5'd1;
                end
              end
            end

            FPU_DONE: begin
              if (!mem_stall_i) begin
                fstate_q <= FPU_IDLE;
              end
            end

            default: fstate_q <= FPU_IDLE;
          endcase
        end
      end

      assign busy_o = ((fstate_q == FPU_IDLE) && req_valid_i && (is_2c_fop || is_iter_fop))
                      || (fstate_q == FPU_ITER);

      always_comb begin
        if ((fstate_q == FPU_2C) || (fstate_q == FPU_DONE)) begin
          gpr_result_o = res_gpr_q;
          fpr_result_o = res_fpr_q;
          fflags_o     = res_flg_q;
        end else begin
          gpr_result_o = comb_gpr;
          fpr_result_o = comb_fpr;
          fflags_o     = comb_flags;
        end
      end
    end
  endgenerate

endmodule

`endif // MS32_FPU_SV
