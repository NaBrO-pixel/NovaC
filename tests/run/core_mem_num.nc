// core.mem and core.num (F-507, D-087): moving values in and out of places
// without dropping them, byte operations, numeric helpers over Ord and
// Integer, and integer parsing at the edges of i64 and u64.
@mode(controlled) module core_mem_num;
import std.io;
import core.mem;
import core.num;

struct R { i32 id; }
impl R { void drop(Self& self) { io.println("drop {}", self->id); } }

int main(void) {
    R a = {1};
    R b = {2};
    mem.swap(&mut a, &mut b);
    io.println("{} {}", a.id, b.id);
    R old = mem.replace(&mut a, R{3});
    io.println("old {} a {}", old.id, a.id);
    mem.drop(old);
    io.println("after drop");
    u8[8] buf = {};
    mem.fill(&mut buf, 7);
    mem.copy(&mut buf, "abc");
    io.println("{} {} {} {}", buf[0], buf[3], mem.equal("ab", "ab"), mem.equal("ab", "ac"));
    io.println("{} {} {} {}", mem.align_up(13, 8), num.min(3, -4), num.max(2.5, 1.0), num.clamp(300, 0, 255));
    io.println("{} {} {} {}", num.abs(-7), num.gcd(-12, 18), num.pow(3, 4), num.pow::<u64>(2, 63));
    io.println("{} {} {}", num.is_power_of_two(64), num.is_power_of_two(0), num.abs::<u8>(200));
    if (num.parse_i64("-9223372036854775808") is ok(v)) { io.println("v {}", v); }
    if (num.parse_i64("9223372036854775808") is err(e)) { io.println("overflow {}", e == num.ParseError.Overflow); }
    if (num.parse_u64("+18446744073709551615") is ok(u)) { io.println("u {}", u); }
    if (num.parse_u64("18446744073709551616") is err(e2)) { io.println("overflow {}", e2 == num.ParseError.Overflow); }
    io.println("{} {} {} {}", num.parse_u64("").is_err(), num.parse_u64("1x").is_err(), num.parse_i64("-+1").is_err(),
               num.parse_i64("-").is_err());
    io.println("{}", num.parse_i64("+120").unwrap());
    return 0;
}
// STDOUT: 2 1
// STDOUT: old 2 a 3
// STDOUT: drop 2
// STDOUT: after drop
// STDOUT: 97 7 true false
// STDOUT: 16 -4 2.500000 255
// STDOUT: 7 6 81 9223372036854775808
// STDOUT: true false 200
// STDOUT: v -9223372036854775808
// STDOUT: overflow true
// STDOUT: u 18446744073709551615
// STDOUT: overflow true
// STDOUT: true true true true
// STDOUT: 120
// STDOUT: drop 1
// STDOUT: drop 3
