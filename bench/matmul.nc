// Dense f64 matrix multiplication: nested loops over two-dimensional arrays.
module matmul;
import std.io;
@config constexpr usize N = 200;
@config constexpr u32 REPS = 60;
int main(void) {
    f64[N][N] a = {};
    f64[N][N] b = {};
    f64[N][N] c = {};
    for (usize i = 0; i < N; i++)
        for (usize j = 0; j < N; j++) {
            a[i][j] = f64((i * 7 + j * 3) % 17) / 8.0;
            b[i][j] = f64((i * 5 + j * 11) % 13) / 4.0;
        }
    f64 trace = 0.0;
    for (u32 r = 0; r < REPS; r++) {
        for (usize i = 0; i < N; i++)
            for (usize j = 0; j < N; j++) c[i][j] = 0.0;
        for (usize i = 0; i < N; i++)
            for (usize k = 0; k < N; k++) {
                f64 aik = a[i][k];
                for (usize j = 0; j < N; j++) c[i][j] = c[i][j] + aik * b[k][j];
            }
        trace = 0.0;
        for (usize i = 0; i < N; i++) trace = trace + c[i][i];
    }
    io.println("{}", i64(trace));
    return 0;
}
