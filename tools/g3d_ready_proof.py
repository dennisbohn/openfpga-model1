# g3d_mem: c_ready[3] and c_ready[4] said directly equal the old formulation (through pick) for every input.
import itertools
W_MIR = 5
def old(busy, req, tgt, rr0, a_want, la, mq_any):
    any_ = [0, 0, 0]; pick = [0, 0, 0]
    for c in (2, 1, 0):
        if req[c] and tgt[c] == 0: any_[0] = 1; pick[0] = c
    if req[1] and tgt[1] == 1 and (not rr0 or not (req[2] and tgt[2] == 1)): any_[1] = 1; pick[1] = 1
    elif req[2] and tgt[2] == 1: any_[1] = 1; pick[1] = 2
    if req[3] and tgt[3] == 1 and (not a_want[1] or la[1]): any_[1] = 1; pick[1] = 3
    for c in (1, 2):
        if req[c] and tgt[c] == 2: any_[2] = 1; pick[2] = c
    if req[0] and tgt[0] == 2: any_[2] = 1; pick[2] = 0
    if req[3] and tgt[3] == 2 and (not a_want[2] or la[2]): any_[2] = 1; pick[2] = 3
    if mq_any: any_[2] = 1; pick[2] = W_MIR
    for m in (1, 2):
        if req[4] and tgt[4] == m: any_[m] = 1; pick[m] = 4
    r = [0] * 5
    for m in range(3):
        if not busy[m] and any_[m] and pick[m] != W_MIR: r[pick[m]] = 1
    return r
def new(busy, req, tgt, rr0, a_want, la, mq_any):
    r = old(busy, req, tgt, rr0, a_want, la, mq_any)
    take3 = [0, 0, 0]; take4 = [0, 0, 0]
    for m in (1, 2):
        take4[m] = req[4] and tgt[4] == m
        take3[m] = req[3] and tgt[3] == m and (not a_want[m] or la[m]) and not take4[m] and not (m == 2 and mq_any)
    r[3] = int(bool((not busy[1] and take3[1]) or (not busy[2] and take3[2])))
    r[4] = int(bool((not busy[1] and take4[1]) or (not busy[2] and take4[2])))
    return r
n = 0
B = (0, 1)
for busy in itertools.product(B, repeat=3):
  for req in itertools.product(B, repeat=5):
    for t0, t1, t2 in itertools.product(range(4), repeat=3):
      for t3, t4 in itertools.product((1, 2), repeat=2):
        tgt = (t0, t1, t2, t3, t4)
        for rr0, aw1, aw2, la1, la2, mq in itertools.product(B, repeat=6):
            a = old(busy, req, tgt, rr0, (0, aw1, aw2), (0, la1, la2), mq)
            b = new(busy, req, tgt, rr0, (0, aw1, aw2), (0, la1, la2), mq)
            n += 1
            if a != b:
                print("DIFFERENT", busy, req, tgt, rr0, aw1, aw2, la1, la2, mq, a, b); raise SystemExit(1)
print("equal for all", n, "inputs")
