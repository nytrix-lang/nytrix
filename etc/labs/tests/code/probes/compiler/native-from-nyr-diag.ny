mut value = 1
mut values = [10, 20]

fn choose(int index) int { values[index] }
print("native bundle string ok")
value = choose(1)
assert(value == 20, "native-from-NYR compilation preserves indexed lookup")
0
