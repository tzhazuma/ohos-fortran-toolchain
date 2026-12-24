      SUBROUTINE SOLVE_SYSTEM(N, A, B, INFO)
C     Fortran 77 wrapper around LAPACK DGESV (solve A*X=B, A is N*N).
C     B is overwritten with the solution X. A is overwritten with LU factors.
      IMPLICIT NONE
      INTEGER N, INFO
      DOUBLE PRECISION A(N,N), B(N)
      INTEGER IPIV(N)
      EXTERNAL DGESV
C
      CALL DGESV(N, 1, A, N, IPIV, B, N, INFO)
      RETURN
      END
