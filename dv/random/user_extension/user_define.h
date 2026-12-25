# Included at the top of every generated program.
# riscv-dv always reads mhartid at the start. This core has no CSRs, and with one hart mhartid is 0.
.macro csrr rd, csr
  li \rd, 0
.endm
