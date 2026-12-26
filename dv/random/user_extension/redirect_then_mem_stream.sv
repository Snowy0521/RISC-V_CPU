// A branch or a jump with a memory access right behind it, on the wrong path if it is taken.
//
//           la    base, region + n
//           la    t, target                  JALR only
//           <0-2 random instructions>
//           beq   r, r, target               or: jal, jalr. Half of the branches are always taken,
//                                            the others are a random compare
//           sw    r, k(base)                 one or two stores, sb/sh/sw
//     or:   lw    d, k(base)                 lb/lh/lw/lbu/lhu
//           add   r, d, r                    reads d: a load-use stall
//           <0-2 random instructions>
//   target:
//           <random instruction>
//
// What goes wrong if the hardware is wrong:
//   store     flushed too late, it writes memory but does not retire. The trace looks right, only the
//             final memory shows it.
//   load-use  the branch resolves in MEM while the load is in EX and its user in ID, so stall and flush
//             are both 1. The flush must win, or the target is lost or the user survives.
// Both directions of the branch matter: not taken, the same instructions must execute.
// The stock riscv-dv streams produce none of this: in 8 programs, 0 of 369 taken branches had a store
// behind them, and 0 of 1561 jumps.
class redirect_then_mem_stream extends branch_stream_base;

  `uvm_object_utils(redirect_then_mem_stream)

  int region_size;
  int base_offset;        // base register = start of the region + base_offset
  riscv_reg_t base_reg;

  function new(string name = "");
    super.new(name);
  endfunction

  function void post_randomize();
    string target = {label, "_target"};
    int region = $urandom_range(0, cfg.mem_region.size() - 1);
    int redirect = $urandom_range(0, 3);
    riscv_reg_t target_reg;

    instr_list.delete();
    reserved_rd.delete();
    setup_allowed_instr(.no_branch(1), .no_load_store(1));

    // The la come first, so that nothing stands between the branch or jump and the memory access
    region_size = cfg.mem_region[region].size_in_bytes;
    base_offset = $urandom_range(0, region_size - 1);
    base_reg = add_la($sformatf("%0s+%0d", cfg.mem_region[region].name, base_offset));
    if (redirect == 3) target_reg = add_la(target);
    add_random($urandom_range(0, 2));

    case (redirect)
      2: add_jal(target);
      3: add_jalr(target_reg, 0);
      default: add_branch(target, .always_taken($urandom_range(0, 1)));
    endcase

    if ($urandom_range(0, 1)) begin
      repeat ($urandom_range(1, 2)) add_store();
    end else begin
      add_load_use();
    end
    add_random($urandom_range(0, 2));
    add_random(1);

    make_atomic();
    set_label(instr_list.size() - 1, target);
  endfunction

  // The offset of an aligned address inside the region, near the base register
  function string rand_offset(int width_log2);
    int addr = base_offset + $urandom_range(0, 2047) - 1024;
    if (addr < 0) addr = 0;
    if (addr > region_size - 4) addr = region_size - 4;
    addr = (addr >> width_log2) << width_log2;
    return $sformatf("%0d", addr - base_offset);
  endfunction

  function void add_store();
    riscv_instr_name_t names[3] = '{SB, SH, SW};
    int width_log2 = $urandom_range(0, 2);
    riscv_instr store = riscv_instr::get_instr(names[width_log2]);
    `DV_CHECK_RANDOMIZE_WITH_FATAL(store, rs1 == base_reg;)
    store.imm_str = rand_offset(width_log2);
    store.process_load_store = 0;  // keep this offset
    instr_list.push_back(store);
  endfunction

  function void add_load_use();
    riscv_instr_name_t names[5] = '{LB, LH, LW, LBU, LHU};
    riscv_instr_name_t users[$] = {ADD, SUB, XOR, OR, AND, SLT, SLTU, SLL, SRL, SRA};
    int i = $urandom_range(0, 4);
    riscv_instr load = riscv_instr::get_instr(names[i]);
    riscv_instr user = riscv_instr::get_rand_instr(.include_instr(users));
    riscv_reg_t d;
    `DV_CHECK_RANDOMIZE_WITH_FATAL(load,
      rs1 == base_reg;
      !(rd inside {cfg.reserved_regs, reserved_rd, ZERO});
    )
    load.imm_str = rand_offset(i % 3);  // LBU, LHU: 3, 4 -> 0, 1
    load.process_load_store = 0;
    instr_list.push_back(load);
    d = load.rd;
    if ($urandom_range(0, 1)) begin
      `DV_CHECK_RANDOMIZE_WITH_FATAL(user, rs1 == d; !(rd inside {cfg.reserved_regs, reserved_rd});)
    end else begin
      `DV_CHECK_RANDOMIZE_WITH_FATAL(user, rs2 == d; !(rd inside {cfg.reserved_regs, reserved_rd});)
    end
    instr_list.push_back(user);
  endfunction

endclass
