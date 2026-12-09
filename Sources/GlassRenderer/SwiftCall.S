// Calls into SwiftUI's private, resilient API whose calling convention C cannot spell (GlassDiffusion.swift).
#if defined(__arm64__)
// void GRSwiftSetIndirect(void *fn, void *self, const void *value): a setter of a resilient value (passed by address,
// x0) on a struct whose address goes in x20 (swiftself).
.globl _GRSwiftSetIndirect
.p2align 2
_GRSwiftSetIndirect:
  stp x29, x30, [sp, #-32]!
  mov x29, sp
  str x20, [sp, #16]
  mov x16, x0
  mov x20, x1
  mov x0, x2
  blr x16
  ldr x20, [sp, #16]
  ldp x29, x30, [sp], #32
  ret
// void GRSwiftStaticFloatIndirect(void *fn, void *out, float a): a static func (Float) -> a resilient value, returned
// indirectly (x8).
.globl _GRSwiftStaticFloatIndirect
.p2align 2
_GRSwiftStaticFloatIndirect:
  stp x29, x30, [sp, #-16]!
  mov x29, sp
  mov x8, x1
  blr x0
  ldp x29, x30, [sp], #16
  ret
#endif
