// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module qualcore

import devcore
import os

const composer_project = '{
  "name": "vinix/reference-project",
  "version": "1.0.0",
  "require": {"vinix/answer": "1.0.0"},
  "repositories": [
    {"type": "path", "url": "packages/answer", "options": {"symlink": false, "reference": "config"}},
    {"packagist.org": false}
  ],
  "config": {"allow-plugins": false}
}
'

const composer_library = r'{
  "name": "vinix/answer",
  "version": "1.0.0",
  "autoload": {"psr-4": {"Vinix\\Answer\\": "src/"}}
}
'

const php_library = r'<?php
declare(strict_types=1);
namespace Vinix\Answer;

final class Total {
    public static function sum(array $terms): int {
        return array_sum($terms);
    }
}
'

const php_project = r'<?php
declare(strict_types=1);
require __DIR__ . "/vendor/autoload.php";

$total = (string) Vinix\Answer\Total::sum([9, 13, 20]);
$packed = gzcompress($total);
if ($packed === false || gzuncompress($packed) !== "42" ||
    file_put_contents($argv[1], $total) !== 2 || file_get_contents($argv[1]) !== $total) {
    exit(1);
}
echo "VINIX-TOOLCHAIN:PASS\n";
'

fn (mut runner Runner) php_project() ! {
	php := tool('php')!
	composer := tool('composer')!
	modules := os.dir(os.dir(php)) + '/lib/php'
	mut options := ['-d', 'pcre.jit=0']
	if os.is_file(modules + '/phar.so') {
		options = ['-n', ...options, '-d', 'extension_dir=' + modules]
		for module_name in ['curl', 'iconv', 'mbstring', 'openssl', 'phar', 'zip'] {
			options << ['-d', 'extension=' + module_name]
		}
	}
	flags := ['--no-plugins', '--no-scripts', '--no-interaction', '--no-ansi', '--no-progress']
	os.mkdir_all(runner.work + '/packages/answer/src')!
	runner.write('composer.json', composer_project)!
	runner.write('packages/answer/composer.json', composer_library)!
	runner.write('packages/answer/src/Total.php', php_library)!
	runner.write('project.php', php_project)!
	lockfile := runner.work + '/composer.lock'
	installed := runner.work + '/vendor/vinix/answer/src/Total.php'
	source := runner.work + '/packages/answer/src/Total.php'
	autoload := runner.work + '/vendor/autoload.php'
	if runner.command(php, [...options, '-l', 'project.php'])!.trim_space() !=
		'No syntax errors detected in project.php' {
		return error('PHP syntax check returned unexpected output')
	}
	runner.command(php, [...options, composer, 'update', ...flags, '--no-audit'])!
	lock_hash := devcore.file_hash(lockfile)!
	autoload_hash := devcore.file_hash(autoload)!
	if os.is_link(runner.work + '/vendor/vinix/answer') || devcore.file_hash(installed)! !=
		devcore.file_hash(source)! {
		return error('Composer did not copy the local dependency')
	}
	os.cp(lockfile, runner.work + '/composer-update.lock')!
	if runner.command(php, [...options, 'project.php', 'update.data'])!.trim_space() != marker
		|| os.read_file(runner.work + '/update.data')! != '42' {
		return error('PHP project failed after Composer update')
	}
	os.rmdir_all(runner.work + '/vendor')!
	runner.command(php, [...options, composer, 'install', ...flags])!
	if devcore.file_hash(lockfile)! != lock_hash || devcore.file_hash(autoload)! != autoload_hash
		|| os.is_link(runner.work + '/vendor/vinix/answer') || devcore.file_hash(installed)! !=
		devcore.file_hash(source)! {
		return error('Composer reinstall changed the lock, autoloader or copied dependency')
	}
	if runner.command(php, [...options, 'project.php', 'project.data'])!.trim_space() != marker
		|| os.read_file(runner.work + '/project.data')! != '42' {
		return error('PHP project failed after Composer install')
	}
}
