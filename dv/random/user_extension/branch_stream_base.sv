// Shared by the streams that put a chosen instruction right behind a branch.
class branch_stream_base extends riscv_rand_instr_stream;

  `uvm_object_utils(branch_stream_base)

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

  // always_taken = 1: the branch is taken whatever the registers hold. 0: a random compare.
  function void add_branch(string target, bit always_taken);
    riscv_instr_name_t taken_if_equal[$] = {BEQ, BGE, BGEU};
    riscv_instr_name_t any_branch[$] = {BEQ, BNE, BLT, BGE, BLTU, BGEU};
    riscv_instr branch;
    if (always_taken) begin
      branch = riscv_instr::get_rand_instr(.include_instr(taken_if_equal));
      `DV_CHECK_RANDOMIZE_WITH_FATAL(branch, rs1 == rs2;)
    end else begin
      branch = riscv_instr::get_rand_instr(.include_instr(any_branch));
      `DV_CHECK_RANDOMIZE_FATAL(branch)
    end
    branch.imm_str = target;
    branch.branch_assigned = 1'b1;  // keep this target, riscv-dv would pick a random one
    branch.comment = $sformatf("start %0s", get_name());
    instr_list.push_back(branch);
  endfunction

  // Call before set_label. atomic: riscv-dv must not insert anything between these instructions.
  function void make_atomic();
    foreach (instr_list[i]) begin
      instr_list[i].atomic = 1'b1;
      instr_list[i].has_label = 1'b0;
    end
    set_label(0, label);
  endfunction

  function void set_label(int idx, string name);
    instr_list[idx].label = name;
    instr_list[idx].has_label = 1'b1;
  endfunction

endclass
