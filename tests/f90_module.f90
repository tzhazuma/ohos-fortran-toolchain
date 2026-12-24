! Fortran 90/95/2008 module exercising .mod generation, intrinsics, allocatables,
! and a C-callable API that calls the Fortran 77 + LAPACK routine.
module ohos_probe_mod
  implicit none
  integer, parameter :: dp = kind(1.0d0)
contains
  function residual_norm2(n, a, x, b) result(r)
    integer, intent(in) :: n
    real(dp), intent(in) :: a(n,n), x(n), b(n)
    real(dp) :: r
    real(dp) :: ax(n), diff(n)
    ax = matmul(a, x)
    diff = ax - b
    r = sqrt(sum(diff * diff))
  end function residual_norm2

  logical function check_pi() result(ok)
    real(dp) :: pi
    pi = acos(-1.0_dp)
    ok = abs(pi - 3.14159265358979323846_dp) < 1.0e-14_dp
  end function check_pi
end module ohos_probe_mod

module probe_api
  use iso_c_binding
  use ohos_probe_mod
  implicit none
contains
  subroutine probe_solve(n, a, b, x, res, info) bind(C, name="probe_solve")
    integer(c_int), value :: n
    real(c_double), intent(in) :: a(n,n), b(n)
    real(c_double), intent(out) :: x(n), res
    integer(c_int), intent(out) :: info
    real(dp) :: a_copy(n,n), b_copy(n)
    external solve_system
    a_copy = a
    b_copy = b
    call solve_system(n, a_copy, b_copy, info)
    x = b_copy
    res = residual_norm2(n, a, x, b)
  end subroutine probe_solve

  function probe_f90_features() result(v) bind(C, name="probe_f90_features")
    real(c_double) :: v
    real(dp) :: m(3,3), t(3,3), y(3)
    integer :: ok
    m = reshape([1.0_dp, 2.0_dp, 3.0_dp, 4.0_dp, 5.0_dp, 6.0_dp, 7.0_dp, 8.0_dp, 10.0_dp], [3,3])
    t = transpose(m)
    y = matmul(m, [1.0_dp, 0.0_dp, -1.0_dp]) + sum(t, dim=1)
    ok = 1
    if (.not. check_pi()) ok = 0
    v = maxval(y) - minval(y) + sum(y) + real(ok, dp)
  end function probe_f90_features
end module probe_api
