/* C driver calling the Fortran 90 C-interoperable API exported by
 * libfortran_lapack_probe.so (uses dgesv from cross-built OpenBLAS LAPACK). */
#include <math.h>
#include <stdio.h>

extern void probe_solve(const int *n, const double *a, const double *b,
                        double *x, double *res, int *info);
extern double probe_f90_features(void);

int main(void) {
    const int n = 4;
    double a[4][4] = {
        { 2.0,  1.0, -1.0,  3.0},
        { 4.0, -2.0,  5.0,  1.0},
        {-2.0,  3.0,  1.0,  2.0},
        { 1.0,  1.0,  4.0, -3.0}
    };
    const double exact[4] = {1.0, 2.0, -1.0, 0.5};
    double b[4], x[4], res = 0.0, feats;
    int info = -999, i, j, failures = 0;

    for (i = 0; i < n; i++) {
        b[i] = 0.0;
        for (j = 0; j < n; j++) b[i] += a[i][j] * exact[j];
    }
    probe_solve(&n, &a[0][0], b, x, &res, &info);
    printf("dgesv info = %d\n", info);
    printf("residual norm = %.4e\n", res);
    printf("solution = %8.4f %8.4f %8.4f %8.4f\n", x[0], x[1], x[2], x[3]);
    if (info != 0) failures++;
    if (!(res < 1e-10)) failures++;
    for (i = 0; i < n; i++)
        if (fabs(x[i] - exact[i]) > 1e-10) failures++;

    feats = probe_f90_features();
    printf("f90 features = %.4f (expected 34.0)\n", feats);
    if (fabs(feats - 34.0) > 1e-10) failures++;

    if (failures) {
        printf("PROBE_FAILED failures=%d\n", failures);
        return 1;
    }
    printf("PROBE_OK\n");
    return 0;
}
