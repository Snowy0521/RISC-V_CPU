// A branch with a JAL or JALR right behind it.
//
// The branch resolves in MEM, the jump in EX, so when the branch is taken both want to set the PC
// in the same cycle. The branch is older and must win. The stock riscv-dv streams never put a jump
// directly after a taken branch (0 of 537 taken branches in 8 programs).
//
//           la    base, jump_target - k      JALR only
//           <0-2 random instructions>
//           beq   r, r, branch_target        3 of 4 always taken, else a random compare
//           jalr  rd, k(base)                or: jal rd, jump_target
//           <0-3 random instructions>        skipped if the branch or the jump is taken
//   branch_target:
//           <1-4 random instructions>        skipped only if the jump is taken
//   jump_target:
//           <random instruction>
//
// If the jump wrongly wins, the instructions at branch_target are missing from the trace.
// Both paths meet at jump_target, so the program is valid whichever way the branch goes.
// For JALR, bit 0 of k + base is random: the hardware must clear it.
class branch_then_jump_stream extends riscv_rand_instr_stream;

  `uvm_object_utils(branch_then_jump_stream)

  function new(string name = "");
    super.new(name);
  endfunction

  function void add_random(int unsigned n);
    riscv_instr instr;
    repeat (n) begin
      randomize_instr(instr);
      instr_list.push_back(instr);
    end
  endfunction

  function void post_randomize();
    riscv_instr_name_t always_taken[$] = {BEQ, BGE, BGEU};  // when rs1 == rs2
    riscv_instr_name_t any_branch[$] = {BEQ, BNE, BLT, BGE, BLTU, BGEU};
    string branch_target = {label, "_branch_target"};
    string jump_target = {label, "_jump_target"};
    bit use_jalr = $urandom_range(0, 1);
    int k = $urandom_range(0, 2047) - 1024;
    int odd = $urandom_range(0, 1);
    riscv_pseudo_instr la;
    riscv_instr branch, jump;
    int branch_target_idx;

    instr_list.delete();
    setup_allowed_instr(.no_branch(1), .no_load_store(1));

    if (use_jalr) begin
      la = riscv_pseudo_instr::type_id::create("la");
      `DV_CHECK_RANDOMIZE_WITH_FATAL(la,
        pseudo_instr_name == LA;
        rd != ZERO;
        !(rd inside {cfg.reserved_regs});
      )
      la.imm_str = $sformatf("%0s-(%0d)", jump_target, k);
      instr_list.push_back(la);
      reserved_rd = {la.rd};  // the random instructions must not overwrite the base
    end
    add_random($urandom_range(0, 2));

    if ($urandom_range(0, 3) != 0) begin
      branch = riscv_instr::get_rand_instr(.include_instr(always_taken));
      `DV_CHECK_RANDOMIZE_WITH_FATAL(branch, rs1 == rs2;)
    end else begin
      branch = riscv_instr::get_rand_instr(.include_instr(any_branch));
      `DV_CHECK_RANDOMIZE_FATAL(branch)
    end
    branch.imm_str = branch_target;
    branch.branch_assigned = 1'b1;  // keep this target, riscv-dv would pick a random one
    instr_list.push_back(branch);

    if (use_jalr) begin
      jump = riscv_instr::get_instr(JALR);
      `DV_CHECK_RANDOMIZE_WITH_FATAL(jump,
        rs1 == la.rd;
        !(rd inside {cfg.reserved_regs});
      )
      jump.imm_str = $sformatf("%0d", k + odd);
    end else begin
      jump = riscv_instr::get_instr(JAL);
      `DV_CHECK_RANDOMIZE_WITH_FATAL(jump, !(rd inside {cfg.reserved_regs});)
      jump.imm_str = jump_target;
    end
    instr_list.push_back(jump);

    add_random($urandom_range(0, 3));
    branch_target_idx = instr_list.size();
    add_random($urandom_range(1, 4));
    add_random(1);

    // atomic: riscv-dv must not insert anything between these instructions
    foreach (instr_list[i]) begin
      instr_list[i].atomic = 1'b1;
      instr_list[i].has_label = 1'b0;
    end
    instr_list[0].label = label;
    instr_list[0].has_label = 1'b1;
    instr_list[branch_target_idx].label = branch_target;
    instr_list[branch_target_idx].has_label = 1'b1;
    instr_list[$].label = jump_target;
    instr_list[$].has_label = 1'b1;
    branch.comment = $sformatf("start %0s", get_name());
  endfunction

endclass
