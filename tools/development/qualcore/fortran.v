// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module qualcore

import os

const fortran_module = 'module vector_ops
  use iso_fortran_env, only: int64
  implicit none
  private
  public :: dot_total
contains
  function dot_total(values, weights) result(total)
    integer(int64), intent(in) :: values(:), weights(:)
    integer(int64) :: total
    total = dot_product(values, weights)
  end function dot_total
end module vector_ops
'

const fortran_main = "program project
  use iso_fortran_env, only: int64
  use vector_ops, only: dot_total
  implicit none
  integer :: output
  integer(int64) :: total
  character(len=2) :: answer, readback
  total = dot_total([2_int64, 3_int64, 4_int64], [3_int64, 4_int64, 6_int64])
  if (total /= 42_int64) stop 1
  write(answer, '(I2)') total
  open(newunit=output, file='project.data', status='replace', access='stream', &
       form='unformatted', action='write')
  write(output) answer
  close(output)
  open(newunit=output, file='project.data', status='old', access='stream', &
       form='unformatted', action='read')
  read(output) readback
  close(output)
  if (readback /= '42') stop 2
  print '(A)', 'VINIX-TOOLCHAIN:PASS'
end program project
"

fn (mut runner Runner) fortran_project() ! {
	compiler := tool('gfortran')!
	readelf := tool('readelf')!
	sdk := os.dir(os.dir(compiler))
	mut flags := ['-std=f2018', '-Wall', '-Wextra', '-Werror', '-fcheck=all', '-O2', '-J.']
	if os.is_dir(sdk + '/sysroot') {
		flags << ['-B' + sdk + '/compiler/', '-B' + sdk + '/bin/', '--sysroot=' + sdk + '/sysroot',
			'-L' + sdk + '/lib']
	}
	runner.write('vector_ops.f90', fortran_module)!
	runner.write('project.f90', fortran_main)!
	runner.command(compiler, [...flags, '-c', 'vector_ops.f90', '-o', 'vector_ops.o'])!
	runner.command(compiler, [...flags, 'project.f90', 'vector_ops.o', '-o', 'project'])!
	if !runner.command(readelf, ['-d', 'project'])!.contains('Shared library: [libgfortran.so.5]') {
		return error('Fortran project did not link the shared GNU Fortran runtime')
	}
	runner.verify_binary('project')!
	if os.read_file(runner.work + '/project.data')! != '42' {
		return error('Fortran project wrote an unexpected numerical result')
	}
}
