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
class branch_then_jump_stream extends branch_stream_base;

  `uvm_object_utils(branch_then_jump_stream)

  function new(string name = "");
    super.new(name);
  endfunction

  function void post_randomize();
    string branch_target = {label, "_branch_target"};
    string jump_target = {label, "_jump_target"};
    bit use_jalr = $urandom_range(0, 1);
    int k = $urandom_range(0, 2047) - 1024;
    int odd = $urandom_range(0, 1);
    riscv_reg_t base;
    int branch_target_idx;

    instr_list.delete();
    reserved_rd.delete();
    setup_allowed_instr(.no_branch(1), .no_load_store(1));

    if (use_jalr) base = add_la($sformatf("%0s-(%0d)", jump_target, k));
    add_random($urandom_range(0, 2));

    add_branch(branch_target, .always_taken($urandom_range(0, 3) != 0));

    if (use_jalr) add_jalr(base, k + odd);
    else add_jal(jump_target);

    add_random($urandom_range(0, 3));
    branch_target_idx = instr_list.size();
    add_random($urandom_range(1, 4));
    add_random(1);

    make_atomic();
    set_label(branch_target_idx, branch_target);
    set_label(instr_list.size() - 1, jump_target);
  endfunction

endclass
