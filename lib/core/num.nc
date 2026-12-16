// core.num (F-507, D-087): small numeric helpers over any ordered or
// integer type, and parsing integers from text without allocation.
//
//     import core.num;
//     i32 c = num.clamp(x, 0, 255);
//     if (num.parse_i64("-42") is ok(v)) { ... }
@mode(controlled) module core.num;
import core.ops.{Ord};

public T min<T: Ord + Copy>(T a, T b) { return b < a ? b : a; }
public T max<T: Ord + Copy>(T a, T b) { return b > a ? b : a; }

// lo if v < lo, hi if v > hi, else v. Panics if lo > hi.
public T clamp<T: Ord + Copy>(T v, T lo, T hi) {
    if (hi < lo) { panic("num.clamp: lo > hi"); }
    return v < lo ? lo : v > hi ? hi : v;
}

// |v|; for the most negative value of a signed type it overflows (a panic
// in checked builds, like any overflow).
public T abs<T: Integer>(T v) { return v < 0 ? 0 - v : v; }

// Greatest common divisor of |a| and |b|; gcd(0, 0) is 0.
public T gcd<T: Integer>(T a, T b) {
    T x = abs(a);
    T y = abs(b);
    while (y != 0) {
        T r = x % y;
        x = y;
        y = r;
    }
    return x;
}

// base to the power exp, by squaring; overflow as for `*`.
public T pow<T: Integer>(T base, u32 exp) {
    T acc = 1;
    T b = base;
    u32 e = exp;
    while (e > 0) {
        if ((e & 1) == 1) { acc = acc * b; }
        e = e >> 1;
        if (e > 0) { b = b * b; }
    }
    return acc;
}

public bool is_power_of_two(u64 v) { return v != 0 && (v & (v - 1)) == 0; }

// Why text is not an integer.
public enum ParseError : u8 { Empty, InvalidDigit, Overflow }

// Decimal digits after an optional '+'; at most u64's maximum.
public result<u64, ParseError> parse_u64(str s) {
    usize i = 0;
    if (s.len > 0 && s[0] == 43) { i = 1; } // '+'
    if (i == s.len) { return err(ParseError.Empty); }
    u64 v = 0;
    for (; i < s.len; i++) {
        u8 c = s[i];
        if (c < 48 || c > 57) { return err(ParseError.InvalidDigit); }
        u64 d = u64(c - 48);
        if (v > (18446744073709551615 - d) / 10) { return err(ParseError.Overflow); }
        v = v * 10 + d;
    }
    return ok(v);
}

// Decimal digits after an optional '+' or '-', within i64's range.
public result<i64, ParseError> parse_i64(str s) {
    bool neg = s.len > 0 && s[0] == 45; // '-'
    u64 limit = neg ? 9223372036854775808 : 9223372036854775807;
    str digits = neg ? s.sub(1, s.len) : s;
    if (neg && digits.len > 0 && digits[0] == 43) { return err(ParseError.InvalidDigit); } // "-+1"
    u64 m = try parse_u64(digits);
    if (m > limit) { return err(ParseError.Overflow); }
    if (!neg) { return ok(i64(m)); }
    if (m == 9223372036854775808) { return ok(-9223372036854775807 - 1); }
    return ok(0 - i64(m));
}
