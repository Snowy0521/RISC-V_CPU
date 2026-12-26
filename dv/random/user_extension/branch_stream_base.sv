// Shared by the streams in this directory.
class branch_stream_base extends riscv_rand_instr_stream;

  `uvm_object_utils(branch_stream_base)

  // Set by add_region_la
  int region_size;
  int base_offset;        // the register holds the start of the region + base_offset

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

  // la <new register>, <symbol>. The random instructions after it do not overwrite the register.
  function riscv_reg_t add_la(string symbol);
    riscv_pseudo_instr la = riscv_pseudo_instr::type_id::create("la");
    `DV_CHECK_RANDOMIZE_WITH_FATAL(la,
      pseudo_instr_name == LA;
      !(rd inside {cfg.reserved_regs, reserved_rd, ZERO});
    )
    la.imm_str = symbol;
    instr_list.push_back(la);
    reserved_rd = {reserved_rd, la.rd};
    return la.rd;
  endfunction

  // la <new register>, <random address in a random data region>, not aligned
  function riscv_reg_t add_region_la();
    int region = $urandom_range(0, cfg.mem_region.size() - 1);
    region_size = cfg.mem_region[region].size_in_bytes;
    base_offset = $urandom_range(0, region_size - 1);
    return add_la($sformatf("%0s+%0d", cfg.mem_region[region].name, base_offset));
  endfunction

  // The offset of an aligned address inside the region, near the register of the last add_region_la
  function string rand_offset(int width_log2);
    int addr = base_offset + $urandom_range(0, 2047) - 1024;
    if (addr < 0) addr = 0;
    if (addr > region_size - 4) addr = region_size - 4;
    addr = (addr >> width_log2) << width_log2;
    return $sformatf("%0d", addr - base_offset);
  endfunction

  // A jump does not overwrite the registers of add_la either: a wrong-path store behind it would then go
  // outside the memory. rd == rs1 of a JALR is fine, it is a case of its own.
  function void add_jal(string target);
    riscv_instr jal = riscv_instr::get_instr(JAL);
    `DV_CHECK_RANDOMIZE_WITH_FATAL(jal, !(rd inside {cfg.reserved_regs, reserved_rd});)
    jal.imm_str = target;
    instr_list.push_back(jal);
  endfunction

  function void add_jalr(riscv_reg_t base, int offset);
    riscv_instr jalr = riscv_instr::get_instr(JALR);
    `DV_CHECK_RANDOMIZE_WITH_FATAL(jalr,
      rs1 == base;
      !(rd inside {cfg.reserved_regs});
      rd == rs1 || !(rd inside {reserved_rd});
    )
    jalr.imm_str = $sformatf("%0d", offset);
    instr_list.push_back(jalr);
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
