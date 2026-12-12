module mobile

import os

// Offline tests for the argument-vector process plumbing: adb_argv builds
// the vector each adb helper runs, and close() runs on_close_cmds one vector
// per command with no shell in between.

fn test_adb_argv_targets_the_session_device() {
	s := MobileSession{
		platform:    .android
		device_udid: 'emulator-5554'
	}
	argv := s.adb_argv(['shell', 'wm', 'size'])
	assert argv.len == 6
	assert argv[0] != ''
	assert argv[1..] == ['-s', 'emulator-5554', 'shell', 'wm', 'size']
}

fn test_adb_argv_omits_device_flag_without_udid() {
	s := MobileSession{
		platform: .android
	}
	argv := s.adb_argv(['devices'])
	assert argv.len == 2
	assert argv[1] == 'devices'
}

fn test_adb_argv_keeps_an_argument_with_spaces_whole() {
	s := MobileSession{
		platform:    .android
		device_udid: 'd1'
	}
	argv := s.adb_argv(['install', '-r', 'C:/my apps/app one.apk'])
	assert argv.last() == 'C:/my apps/app one.apk'
}

fn test_close_runs_every_on_close_cmd_without_a_shell() {
	root := os.join_path(os.vtmp_dir(), 'vebidor_on_close_${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(root)!
	defer {
		os.rmdir_all(root) or {}
	}
	// A shell would split this name at the spaces and treat `&` as a command
	// separator; passed as one argument it names one directory.
	first := os.join_path(root, 'a b & c')
	second := os.join_path(root, 'second')
	mut s := MobileSession{
		platform:      .android
		on_close_cmds: [['git', 'init', '-q', first], ['git', 'init', '-q', second]]
	}
	s.close()
	assert os.is_dir(os.join_path(first, '.git'))
	assert os.is_dir(os.join_path(second, '.git'))
	assert !os.exists(os.join_path(root, 'a'))
}
