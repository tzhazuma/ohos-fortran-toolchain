program fortran_lapack_probe
  use iso_c_binding
  use probe_api
  implicit none
  integer, parameter :: n = 4
  real(c_double) :: a(n,n), b(n), x(n), res, feats
  real(c_double) :: exact(n)
  integer(c_int) :: info, i, j
  integer :: failures

  failures = 0

  ! Nonsymmetric 4x4 matrix with known exact integer solution.
  a(1,:) = [ 2.0_c_double,  1.0_c_double, -1.0_c_double,  3.0_c_double]
  a(2,:) = [ 4.0_c_double, -2.0_c_double,  5.0_c_double,  1.0_c_double]
  a(3,:) = [-2.0_c_double,  3.0_c_double,  1.0_c_double,  2.0_c_double]
  a(4,:) = [ 1.0_c_double,  1.0_c_double,  4.0_c_double, -3.0_c_double]
  exact = [1.0_c_double, 2.0_c_double, -1.0_c_double, 0.5_c_double]
  do i = 1, n
    b(i) = 0.0_c_double
    do j = 1, n
      b(i) = b(i) + a(i,j) * exact(j)
    end do
  end do

  call probe_solve(n, a, b, x, res, info)
  write (*,'(A,1X,I0)') 'dgesv info =', info
  write (*,'(A,1X,ES12.4)') 'residual norm =', res
  write (*,'(A,4F8.4)') 'solution =', x
  if (info /= 0) failures = failures + 1
  if (res > 1.0e-10_c_double) failures = failures + 1
  if (maxval(abs(x - exact)) > 1.0e-10_c_double) failures = failures + 1

  feats = probe_f90_features()
  write (*,'(A,1X,F10.4)') 'f90 features =', feats
  ! expected: y = m*[1,0,-1] + colsum(t) = [1-7+4, 2-8+5, 3-10+6] + [6,11,15]? compute directly
  if (abs(feats - expected_feats()) > 1.0e-10_c_double) failures = failures + 1

  if (failures /= 0) then
    write (*,'(A,I0)') 'PROBE_FAILED failures=', failures
    stop 1
  end if
  write (*,'(A)') 'PROBE_OK'
contains
  pure function expected_feats() result(e)
    real(c_double) :: e
    real(c_double) :: m(3,3), t(3,3), y(3)
    m = reshape([1.0_c_double, 2.0_c_double, 3.0_c_double, 4.0_c_double, 5.0_c_double, 6.0_c_double, 7.0_c_double, 8.0_c_double, 10.0_c_double], [3,3])
    t = transpose(m)
    y = matmul(m, [1.0_c_double, 0.0_c_double, -1.0_c_double]) + sum(t, dim=1)
    e = maxval(y) - minval(y) + sum(y) + 1.0_c_double
  end function expected_feats
end program fortran_lapack_probe
