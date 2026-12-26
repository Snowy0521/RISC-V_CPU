// A branch with one or two stores right behind it.
//
// The branch resolves in MEM. By then the first store is in EX and the second in ID, so when the branch
// is taken both must be flushed before they write memory. A store that is flushed too late does not
// retire: the trace looks right and only the final memory shows it. The stock riscv-dv streams never
// put a store directly after a taken branch (0 of 369 taken branches in 8 programs).
//
//           la    base, region + n
//           <0-2 random instructions>
//           beq   r, r, branch_target        half always taken, else a random compare
//           sw    r, k(base)                 or sb, sh; one or two stores
//           <0-2 random instructions>
//   branch_target:
//           <random instruction>
//
// Both directions matter: taken, the stores must not write; not taken, they must.
// The la comes first, so that nothing stands between the branch and the store.
class branch_then_store_stream extends branch_stream_base;

  `uvm_object_utils(branch_then_store_stream)

  function new(string name = "");
    super.new(name);
  endfunction

  function void post_randomize();
    string branch_target = {label, "_branch_target"};
    int region = $urandom_range(0, cfg.mem_region.size() - 1);
    int size = cfg.mem_region[region].size_in_bytes;
    int base = $urandom_range(0, size - 1);
    riscv_pseudo_instr la;

    instr_list.delete();
    setup_allowed_instr(.no_branch(1), .no_load_store(1));

    la = riscv_pseudo_instr::type_id::create("la");
    `DV_CHECK_RANDOMIZE_WITH_FATAL(la,
      pseudo_instr_name == LA;
      rd != ZERO;
      !(rd inside {cfg.reserved_regs});
    )
    la.imm_str = $sformatf("%0s+%0d", cfg.mem_region[region].name, base);
    instr_list.push_back(la);
    reserved_rd = {la.rd};  // the random instructions must not overwrite the base

    add_random($urandom_range(0, 2));
    add_branch(branch_target, .always_taken($urandom_range(0, 1)));
    repeat ($urandom_range(1, 2)) add_store(la.rd, base, size);
    add_random($urandom_range(0, 2));
    add_random(1);

    make_atomic();
    set_label(instr_list.size() - 1, branch_target);
  endfunction

  // A store of random width to an aligned address inside the region, near base
  function void add_store(riscv_reg_t base_reg, int base, int size);
    riscv_instr_name_t names[3] = '{SB, SH, SW};
    int width_log2 = $urandom_range(0, 2);
    int addr = base + $urandom_range(0, 2047) - 1024;
    riscv_instr store = riscv_instr::get_instr(names[width_log2]);
    if (addr < 0) addr = 0;
    if (addr > size - 4) addr = size - 4;
    addr = (addr >> width_log2) << width_log2;
    `DV_CHECK_RANDOMIZE_WITH_FATAL(store, rs1 == base_reg;)
    store.imm_str = $sformatf("%0d", addr - base);
    store.process_load_store = 0;  // keep this offset
    instr_list.push_back(store);
  endfunction

endclass
