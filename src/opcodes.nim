# The instructions of the interpreter.
#
# Registers instead of a stack machine or a walk over the syntax tree: `x = x + i * 2` in a loop of 10 million rounds
# took 309 instructions for each round in a prototype that walked a tree and 70 in one with this format (original: 105).
#
# An instruction has 8 bytes: the operation, a register `a`, a second operand `c` of 16 bits and `b` with 32 bits, which
# is big enough for all jumps and most constants, so no instruction needs a second word. Comparisons contain their jump.
#
# R: register, K: constant, U: upvalue, RK(x): R[x and 255], or K[-1 - x] if x is negative. With the bit `Temporary` nothing
# reads the register after this, so its value can be moved. pc is behind the instruction.

type
  Op* = enum
    opMove        ## R[a] = R[b]
    opLoadI       ## R[a] = b
    opLoadK       ## R[a] = K[b]
    opLoadNil     ## R[a .. a + b] = nil
    opLoadFalse, opLoadTrue
    opGetUpval    ## R[a] = U[b]
    opSetUpval    ## U[a] = RK(b)
    opNewCell     ## R[a] = cell with R[a], a captured variable begins
    opGetCell     ## R[a] = R[b].cell
    opSetCell     ## R[a].cell = RK(b)
    opGetTabUp    ## R[a] = U[b][K[c]]
    opGetTable    ## R[a] = R[b][R[c]]
    opGetInt      ## R[a] = R[b][c]
    opGetField    ## R[a] = R[b][K[c]], K[c] is a string
    opSetTabUp    ## U[a][K[c]] = RK(b)
    opSetTable    ## R[a][R[c]] = RK(b)
    opSetInt      ## R[a][c] = RK(b)
    opSetField    ## R[a][K[c]] = RK(b)
    opNewTable    ## R[a] = {}, room for b items and c fields
    opSelf        ## R[a + 1] = R[b]; R[a] = R[b][K[c]]
    opAdd, opSub, opMul, opMod, opPow, opDiv, opIdiv, opBand, opBor, opBxor, opShl, opShr
                  ## R[a] = R[b] op R[c]
    opAddK, opSubK, opMulK, opModK, opPowK, opDivK, opIdivK, opBandK, opBorK, opBxorK, opShlK, opShrK
                  ## R[a] = R[b] op K[c]
    opUnm, opBnot, opNot, opLen
                  ## R[a] = op R[b]
    opConcat      ## R[a] = R[b] .. ... .. R[b + c - 1]
    opJmp         ## pc += b
    opTest        ## if truthy(R[a]) == (c != 0): pc += b
    opEq, opNe, opLt, opNotLt, opLe, opNotLe
                  ## if R[a] op R[c]: pc += b
    opEqK, opNeK, opLtK, opNotLtK, opLeK, opNotLeK, opGtK, opNotGtK, opGeK, opNotGeK
                  ## if R[a] op K[c]: pc += b
    opCall        ## R[a], ... = R[a](R[a + 1] ... R[a + b]), b = -1: up to the top. c - 1 results, c = 0: all
    opTailCall    ## return R[a](R[a + 1] ... R[a + b])
    opReturn      ## return R[a] ... R[a + b - 1], b = -1: up to the top
    opReturn0, opReturn1
    opForPrep     ## prepares a numeric loop, pc += b if it does not run at all
    opForLoop     ## next round: pc += b
    opTforPrep    ## the 4th value of a generic loop is closed at its end; pc += b
    opTforCall    ## R[a + 4] ... R[a + 3 + c] = R[a](R[a + 1], R[a + 2])
    opTforLoop    ## if R[a + 4] != nil: R[a + 2] = R[a + 4]; pc += b
    opSetList     ## R[a][n * 50 + i] = R[a + i], 1 <= i <= b and 255, 255: up to the top. n: c and above it the rest of b
    opClosure     ## R[a] = closure of prototype b
    opVararg      ## R[a] ... R[a + c - 2] = extra arguments, c = 0: all
    opTbc         ## R[a] has to be closed at the end of its block
    opClose       ## closes the variables from R[a] on
    opNone        ## never there, so the interpreter needs no test whether an instruction is known

  Ins* = object
    op*: Op
    a*: uint8
    c*: uint16
    b*: int32

const
  Temporary* = 256
  FieldsPerFlush* = 50
  AllItems* = 255         ## in opSetList
  MaxC* = 65535
  InstructionSet* = 2     ## in the header of binary chunks, grows when `Op` or the meaning of an operand changes

proc ins*(op: Op; a, b, c: int): Ins =
  Ins(op: op, a: uint8(a), c: uint16(c), b: int32(b))

proc sourceB*(i: Ins): int32 {.inline.} =
  ## Omit the cached node index when dumping a function or looking up a register.
  if i.op in {opGetField, opGetTabUp, opSelf}: i.b and 255'i32 else: i.b
