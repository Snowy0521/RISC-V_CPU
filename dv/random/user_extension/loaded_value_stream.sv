// A loaded value used as an address, a jump target or a branch operand, 0 to 2 instructions after the load.
//
//           la    p, region + n              JALR: la p, target - k
//           la    s, slot
//           <0-2 random instructions>
//           sw    p, 0(s)                    the memory holds random data: put a valid pointer there first
//           <0-2 random instructions>
//           lw    d, 0(s)                    d = p
//           <0-2 random instructions>        0: stall, then forwarding from MEM/WB. 1: forwarding from MEM/WB.
//                                            2: d is written and read in the same cycle in the register file
//           lw    r, k(d)                    or: sw r, k(d)
//     or:   beq   d, p, target               operands in either order, any of the six branches
//     or:   jalr  r, k(d)
//           <0-2 random instructions>        skipped if the branch or the jump is taken
//   target:
//           <random instruction>
//
// If the stall is missing, the user gets the address of the load (the slot) instead of p. A branch compares d
// with p itself, so the right answer is always "equal"; with a random operand both could go the same way.
// The stock riscv-dv streams take every base address and jump target from la, never from memory: in 8 programs,
// 0 of 337 load-use pairs were of this kind.
class loaded_value_stream extends branch_stream_base;

  `uvm_object_utils(loaded_value_stream)

  function new(string name = "");
    super.new(name);
  endfunction

  function void post_randomize();
    string target = {label, "_target"};
    int user = $urandom_range(0, 3);
    int k = $urandom_range(0, 2047) - 1024;
    string slot;                // offset of the slot from slot_reg
    riscv_reg_t slot_reg, pointer, loaded;

    instr_list.delete();
    reserved_rd.delete();
    setup_allowed_instr(.no_branch(1), .no_load_store(1));

    slot_reg = add_region_la();
    slot = rand_offset(2);
    if (user == 3) pointer = add_la($sformatf("%0s-(%0d)", target, k));
    else pointer = add_region_la();
    add_random($urandom_range(0, 2));

    add_store(SW, slot_reg, slot, pointer);
    add_random($urandom_range(0, 2));
    loaded = add_load(LW, slot_reg, slot);
    reserved_rd = {reserved_rd, loaded};
    add_random($urandom_range(0, 2));

    case (user)
      0: add_rand_load(loaded);
      1: add_rand_store(loaded);
      2: add_compare(loaded, pointer, target);
      3: add_jalr(loaded, k + $urandom_range(0, 1));  // the hardware must clear bit 0
    endcase
    add_random($urandom_range(0, 2));
    add_random(1);

    make_atomic();
    set_label(instr_list.size() - 1, target);
  endfunction

  // store <data>, <offset>(<base>)
  function void add_store(riscv_instr_name_t name, riscv_reg_t base, string offset, riscv_reg_t data);
    riscv_instr store = riscv_instr::get_instr(name);
    `DV_CHECK_RANDOMIZE_WITH_FATAL(store, rs1 == base; rs2 == data;)
    push_mem(store, offset);
  endfunction

  // load <new register>, <offset>(<base>)
  function riscv_reg_t add_load(riscv_instr_name_t name, riscv_reg_t base, string offset);
    riscv_instr load = riscv_instr::get_instr(name);
    `DV_CHECK_RANDOMIZE_WITH_FATAL(load,
      rs1 == base;
      !(rd inside {cfg.reserved_regs, reserved_rd, ZERO});
    )
    push_mem(load, offset);
    return load.rd;
  endfunction

  function void add_rand_load(riscv_reg_t base);
    riscv_instr_name_t names[5] = '{LB, LH, LW, LBU, LHU};
    int i = $urandom_range(0, 4);
    void'(add_load(names[i], base, rand_offset(i % 3)));  // LBU, LHU: 3, 4 -> 0, 1
  endfunction

  function void add_rand_store(riscv_reg_t base);
    riscv_instr_name_t names[3] = '{SB, SH, SW};
    int width_log2 = $urandom_range(0, 2);
    riscv_instr store = riscv_instr::get_instr(names[width_log2]);
    `DV_CHECK_RANDOMIZE_WITH_FATAL(store, rs1 == base;)
    push_mem(store, rand_offset(width_log2));
  endfunction

  function void push_mem(riscv_instr instr, string offset);
    instr.imm_str = offset;
    instr.process_load_store = 0;  // keep this offset
    instr_list.push_back(instr);
  endfunction

  function void add_compare(riscv_reg_t a, riscv_reg_t b, string target);
    riscv_instr_name_t names[$] = {BEQ, BNE, BLT, BGE, BLTU, BGEU};
    riscv_instr branch = riscv_instr::get_rand_instr(.include_instr(names));
    bit swap = $urandom_range(0, 1);
    `DV_CHECK_RANDOMIZE_WITH_FATAL(branch, rs1 == (swap ? b : a); rs2 == (swap ? a : b);)
    branch.imm_str = target;
    branch.branch_assigned = 1'b1;  // keep this target, riscv-dv would pick a random one
    instr_list.push_back(branch);
  endfunction

endclass
