// Calls into SwiftUI's resilient private glass getters (iOS 26: Material._GlassVariant), whose results come back
// indirectly. Used by Helper.swift.
// void tramp_get(void *fn, void *out): calls a Swift function with no arguments whose result is returned indirectly (x8).
.globl _tramp_get
.p2align 2
_tramp_get:
  stp x29, x30, [sp, #-16]!
  mov x29, sp
  mov x8, x1
  blr x0
  ldp x29, x30, [sp], #16
  ret
// void tramp_1(void *fn, void *out, void *arg): one indirect argument (x0), indirect result (x8).
.globl _tramp_1
.p2align 2
_tramp_1:
  stp x29, x30, [sp, #-16]!
  mov x29, sp
  mov x8, x1
  mov x9, x0
  mov x0, x2
  blr x9
  ldp x29, x30, [sp], #16
  ret
// void tramp_set(void *fn, void *self, const void *value): a setter of a resilient value (by address, x0) on a struct
// whose address goes in x20 (swiftself).
.globl _tramp_set
.p2align 2
_tramp_set:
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
// void tramp_float(void *fn, void *out, float a): a static func (Float) -> a resilient value, returned indirectly (x8).
.globl _tramp_float
.p2align 2
_tramp_float:
  stp x29, x30, [sp, #-16]!
  mov x29, sp
  mov x8, x1
  blr x0
  ldp x29, x30, [sp], #16
  ret
