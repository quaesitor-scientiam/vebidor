module mobile

import os

// Offline tests for the mobile module's calls to adb, xcrun and go-ios.
// testsuite_begin builds testdata/fake_adb.v into a temporary folder, copies
// it there as `xcrun` and `ios` too, and puts that folder first on PATH, so
// a call by bare name runs the fake. The fake logs the name it ran under and
// its argument vector, and answers from a per-test script (see
// testdata/fake_adb.v for the format).

const fake_dir = os.join_path(os.vtmp_dir(), 'vebidor_fake_adb_${os.getpid()}')
const fake_log = os.join_path(fake_dir, 'calls.log')
const fake_script = os.join_path(fake_dir, 'script.tsv')
const app = 'com.example.app'

fn testsuite_begin() {
	os.rmdir_all(fake_dir) or {}
	os.mkdir_all(fake_dir) or { panic(err) }
	// The fake is a separate program: keep the outer VFLAGS (a -prod or -cc
	// choice meant for this test) out of its build.
	os.unsetenv('VFLAGS')
	exe := os.join_path(fake_dir, 'adb' + exe_suffix())
	src := os.join_path(@DIR, 'testdata', 'fake_adb.v')
	r := os.exec([@VEXE, '-o', exe, src])
	if r.exit_code != 0 {
		panic('building the fake adb failed: ${r.output}')
	}
	for name in ['xcrun', 'ios'] {
		os.cp(exe, os.join_path(fake_dir, name + exe_suffix())) or { panic(err) }
		$if !windows {
			os.chmod(os.join_path(fake_dir, name), 0o755) or { panic(err) }
		}
	}
	os.setenv('PATH', fake_dir + os.path_delimiter + os.getenv('PATH'), true)
	os.setenv('FAKE_ADB_LOG', fake_log, true)
	os.setenv('FAKE_ADB_SCRIPT', fake_script, true)
}

fn testsuite_end() {
	os.rmdir_all(fake_dir) or {}
}

// script resets the call log and writes the fake's rules for one test.
fn script(rules []string) {
	os.rm(fake_log) or {}
	os.write_file(fake_script, rules.join('\n') + '\n') or { panic(err) }
}

// all_calls returns every logged invocation of the fake, program name first.
fn all_calls() [][]string {
	lines := os.read_lines(fake_log) or { return [][]string{} }
	return lines.map(it.split('\t'))
}

// calls returns each logged adb invocation as its argument list, without the
// program name. A test that must also see other programs uses all_calls.
fn calls() [][]string {
	return all_calls().filter(it[0] == 'adb').map(it[1..])
}

fn android() MobileSession {
	return MobileSession{
		platform:    .android
		device_udid: 'emu-1'
	}
}

fn test_the_fake_adb_is_the_one_found() {
	script([])
	assert detect_adb()! == 'adb'
	android().adb_exec(['devices'])!
	assert all_calls() == [['adb', '-s', 'emu-1', 'devices']]
}

fn test_adb_capture_returns_output_on_success() {
	script(['wm size\t0\tPhysical size: 1080x2400\\n'])
	out := android().adb_capture(['shell', 'wm', 'size'])!
	assert out.trim_space() == 'Physical size: 1080x2400'
}

fn test_adb_capture_fails_on_a_nonzero_exit_and_names_it() {
	script(['force-stop\t3\tno such package\\n'])
	android().terminate_app(app) or {
		assert err.msg().contains('exit 3')
		assert err.msg().contains('no such package')
		assert calls() == [['-s', 'emu-1', 'shell', 'am', 'force-stop', app]]
		return
	}
	assert false, 'terminate_app should fail when adb exits 3'
}

fn test_terminate_app_succeeds_on_exit_zero() {
	script([])
	android().terminate_app(app)!
	assert calls() == [['-s', 'emu-1', 'shell', 'am', 'force-stop', app]]
}

fn test_adb_capture_soft_ignores_the_exit_code() {
	script(['pidof\t1\tgone'])
	assert android().adb_capture_soft(['shell', 'pidof', app]) == 'gone'
}

fn test_activate_app_starts_the_resolved_component() {
	script(['resolve-activity\t0\tpriority=0 preferredOrder=0\\n${app}/.MainActivity\\n'])
	android().activate_app(app)!
	c := calls()
	assert c.len == 2
	assert c[0] == ['-s', 'emu-1', 'shell', 'cmd', 'package', 'resolve-activity', '--brief', app]
	assert c[1] == ['-s', 'emu-1', 'shell', 'am', 'start', '-n', '${app}/.MainActivity']
}

fn test_activate_app_falls_back_to_monkey_when_nothing_resolves() {
	script(['resolve-activity\t0\tNo activity found\\n', 'monkey\t251\tbogus'])
	android().activate_app(app)!
	c := calls()
	assert c.len == 2
	assert c[1] == ['-s', 'emu-1', 'shell', 'monkey', '-p', app, '-c',
		'android.intent.category.LAUNCHER', '1']
}

fn test_activate_app_falls_back_to_monkey_on_empty_output() {
	script(['resolve-activity\t0\t\\n\\n'])
	android().activate_app(app)!
	c := calls()
	assert c.len == 2
	assert c[1][3] == 'monkey'
}

fn test_query_app_state_not_installed() {
	script(['pm list\t0\tpackage:com.other.app\\n'])
	assert android().query_app_state(app)! == .not_installed
	assert calls().len == 1
}

fn test_query_app_state_not_running_when_pidof_exits_1() {
	script(['pm list\t0\tpackage:${app}\\n', 'pidof\t1\t'])
	assert android().query_app_state(app)! == .not_running
	assert calls().len == 2
}

fn test_query_app_state_foreground_from_a_middle_resumed_line() {
	// Only `mResumedActivity` (no `topResumedActivity`) names the app, and it
	// is neither the first nor the last line.
	listing := 'ACTIVITY MANAGER ACTIVITIES\\n  mResumedActivity: ActivityRecord{1 u0 ${app}/.Main t5}\\n  footer'
	script(['pm list\t0\tpackage:${app}\\n', 'pidof\t0\t1234\\n', 'dumpsys\t0\t${listing}'])
	assert android().query_app_state(app)! == .foreground
	assert calls()[2] == ['-s', 'emu-1', 'shell', 'dumpsys', 'activity', 'activities']
}

fn test_query_app_state_background_when_another_app_is_resumed() {
	// The app appears on a line that is not a resumed line, and the resumed
	// line names another app.
	listing := '  * Task{9 #9 A=${app} U=0}\\n  topResumedActivity=ActivityRecord{2 u0 com.launcher/.Home t1}'
	script(['pm list\t0\tpackage:${app}\\n', 'pidof\t0\t1234\\n', 'dumpsys\t0\t${listing}'])
	assert android().query_app_state(app)! == .background
}

fn test_background_app_negative_seconds_only_sends_home() {
	s := MobileSession{
		platform:    .android
		device_udid: 'emu-1'
		app_id:      app
	}
	script([])
	s.background_app(-1)!
	assert calls() == [['-s', 'emu-1', 'shell', 'input', 'keyevent', 'KEYCODE_HOME']]
}

fn test_background_app_without_an_app_id_does_not_relaunch() {
	script([])
	android().background_app(0)!
	assert calls() == [['-s', 'emu-1', 'shell', 'input', 'keyevent', 'KEYCODE_HOME']]
}

fn test_background_app_relaunches_the_session_app() {
	s := MobileSession{
		platform:    .android
		device_udid: 'emu-1'
		app_id:      app
	}
	script(['resolve-activity\t0\t${app}/.Main\\n'])
	s.background_app(0)!
	c := calls()
	assert c.len == 3
	assert c[2] == ['-s', 'emu-1', 'shell', 'am', 'start', '-n', '${app}/.Main']
}

fn test_install_app_runs_adb_install() {
	apk := os.join_path(fake_dir, 'my app.apk')
	os.write_file(apk, 'not really an apk')!
	script([])
	android().install_app(apk)!
	assert calls() == [['-s', 'emu-1', 'install', '-r', apk]]
}

fn test_install_app_refuses_a_missing_file_without_adb() {
	script([])
	android().install_app(os.join_path(fake_dir, 'missing.apk')) or {
		assert err.msg().contains('file not found')
		assert calls().len == 0
		return
	}
	assert false, 'install_app should refuse a missing file'
}

fn test_install_app_refuses_ios() {
	apk := os.join_path(fake_dir, 'ios.apk')
	os.write_file(apk, 'x')!
	script([])
	s := MobileSession{
		platform: .ios
	}
	s.install_app(apk) or {
		assert err.msg().contains('Android-only')
		assert calls().len == 0
		return
	}
	assert false, 'install_app should refuse iOS'
}

fn test_remove_app_runs_adb_uninstall() {
	script([])
	android().remove_app(app)!
	assert calls() == [['-s', 'emu-1', 'uninstall', app]]
}

fn test_remove_app_refuses_ios() {
	script([])
	s := MobileSession{
		platform: .ios
	}
	s.remove_app(app) or {
		assert err.msg().contains('Android-only')
		assert calls().len == 0
		return
	}
	assert false, 'remove_app should refuse iOS'
}

// --- device_state.v -------------------------------------------------------

fn test_lock_sends_the_sleep_keyevent() {
	script([])
	android().lock()!
	assert calls() == [['-s', 'emu-1', 'shell', 'input', 'keyevent', '223']]
}

fn test_unlock_wakes_then_dismisses_the_keyguard() {
	script([])
	android().unlock()!
	assert calls() == [['-s', 'emu-1', 'shell', 'input', 'keyevent', '224'],
		['-s', 'emu-1', 'shell', 'wm', 'dismiss-keyguard']]
}

fn test_is_locked_when_the_screen_is_asleep() {
	script(['dumpsys power\t0\tmWakefulness=Asleep\\n', 'dumpsys window\t0\tisKeyguardShowing=false\\n'])
	assert android().is_locked()!
	assert calls() == [['-s', 'emu-1', 'shell', 'dumpsys', 'power'],
		['-s', 'emu-1', 'shell', 'dumpsys', 'window']]
}

fn test_is_locked_when_the_screen_is_dozing() {
	script(['dumpsys power\t0\tmWakefulness=Dozing\\n', 'dumpsys window\t0\tisKeyguardShowing=false\\n'])
	assert android().is_locked()!
}

fn test_is_locked_when_only_the_keyguard_shows() {
	script(['dumpsys power\t0\tmWakefulness=Awake\\n', 'dumpsys window\t0\tisKeyguardShowing=true\\n'])
	assert android().is_locked()!
}

fn test_is_not_locked_when_awake_without_keyguard() {
	// Each dumpsys answers with the text that would lock under the other one,
	// so reading the wrong output gives the wrong answer.
	script(['dumpsys power\t0\tmWakefulness=Awake isKeyguardShowing=true\\n',
		'dumpsys window\t0\tisKeyguardShowing=false mWakefulness=Asleep\\n'])
	assert !android().is_locked()!
}

fn test_set_geolocation_on_android_sends_longitude_first() {
	script([])
	android().set_geolocation(1.5, 2.25, 3.75)!
	assert calls() == [['-s', 'emu-1', 'emu', 'geo', 'fix', '2.25', '1.5', '3.75']]
}

fn test_set_geolocation_on_ios_runs_simctl_with_latitude_first() {
	script([])
	s := MobileSession{
		platform:    .ios
		device_udid: 'sim-1'
	}
	s.set_geolocation(1.5, 2.25, 3.75)!
	assert all_calls() == [['xcrun', 'simctl', 'location', 'sim-1', 'set', '1.5,2.25']]
}

fn test_set_geolocation_on_ios_reports_a_simctl_failure() {
	script(['simctl\t4\tInvalid device: sim-1\\n'])
	s := MobileSession{
		platform:    .ios
		device_udid: 'sim-1'
	}
	s.set_geolocation(1.5, 2.25, 0) or {
		assert err.msg().contains('exit 4')
		assert err.msg().contains('Invalid device: sim-1')
		return
	}
	assert false, 'set_geolocation should fail when simctl exits 4'
}

fn test_set_geolocation_on_ios_without_a_udid_runs_nothing() {
	script([])
	s := MobileSession{
		platform: .ios
	}
	s.set_geolocation(1.5, 2.25, 0) or {
		assert err.msg().contains('needs the Simulator udid')
		assert all_calls().len == 0
		return
	}
	assert false, 'set_geolocation on iOS should refuse a session with no udid'
}

fn test_set_network_condition_applies_every_field_in_order() {
	script([])
	android().set_network_condition(
		airplane_mode: true
		wifi:          false
		data:          true
		speed:         'lte'
		delay:         'gprs'
	)!
	assert calls() == [
		['-s', 'emu-1', 'shell', 'cmd', 'connectivity', 'airplane-mode', 'enable'],
		['-s', 'emu-1', 'shell', 'svc', 'wifi', 'disable'],
		['-s', 'emu-1', 'shell', 'svc', 'data', 'enable'],
		['-s', 'emu-1', 'emu', 'network', 'speed', 'lte'],
		['-s', 'emu-1', 'emu', 'network', 'delay', 'gprs'],
	]
}

fn test_set_network_condition_skips_unset_fields() {
	script([])
	android().set_network_condition(data: false)!
	assert calls() == [['-s', 'emu-1', 'shell', 'svc', 'data', 'disable']]
}

fn test_set_network_condition_stops_at_the_first_failure() {
	script(['svc wifi\t1\tno wifi\\n'])
	android().set_network_condition(airplane_mode: false, wifi: true, data: true) or {
		assert err.msg().contains('no wifi')
		assert calls().len == 2
		return
	}
	assert false, 'set_network_condition should fail when svc wifi exits 1'
}

fn test_set_network_condition_refuses_ios() {
	script([])
	s := MobileSession{
		platform: .ios
	}
	s.set_network_condition(wifi: true) or {
		assert err.msg().contains('Android-only')
		assert all_calls().len == 0
		return
	}
	assert false, 'set_network_condition should refuse iOS'
}

// --- codegen_capture.v ----------------------------------------------------

fn test_screen_size_reads_wm_size() {
	script(['wm size\t0\tPhysical size: 1080x2400\\n'])
	w, h := android().screen_size()!
	assert w == 1080
	assert h == 2400
	assert calls() == [['-s', 'emu-1', 'shell', 'wm', 'size']]
}

fn test_screen_size_refuses_output_it_cannot_parse() {
	script(['wm size\t0\tsomething else\\n'])
	android().screen_size() or {
		assert err.msg().contains('could not parse screen size')
		return
	}
	assert false, 'screen_size should refuse unparsable output'
}

fn test_touch_axis_max_reads_getevent_lp() {
	listing := '  ABS_MT_POSITION_X    : value 0, min 0, max 32767, fuzz 0, flat 0\\n' +
		'  ABS_MT_POSITION_Y    : value 0, min 0, max 16383, fuzz 0, flat 0\\n'
	script(['getevent\t0\t${listing}'])
	mx, my := android().touch_axis_max()!
	assert mx == 32767
	assert my == 16383
	assert calls() == [['-s', 'emu-1', 'shell', 'getevent', '-lp']]
}

// --- uia2_bridge.v --------------------------------------------------------

fn test_install_uia2_installs_both_apks() {
	server := os.join_path(fake_dir, 'uia2 server.apk')
	tests := os.join_path(fake_dir, 'uia2 server test.apk')
	os.write_file(server, 'x')!
	os.write_file(tests, 'y')!
	script([])
	install_uia2('emu-1', server, tests)!
	assert calls() == [['-s', 'emu-1', 'install', '-r', server],
		['-s', 'emu-1', 'install', '-r', tests]]
}

fn test_install_uia2_stops_when_the_first_install_fails() {
	server := os.join_path(fake_dir, 'first.apk')
	tests := os.join_path(fake_dir, 'second.apk')
	os.write_file(server, 'x')!
	os.write_file(tests, 'y')!
	script(['first.apk\t1\tINSTALL_FAILED_OLDER_SDK\\n'])
	install_uia2('emu-1', server, tests) or {
		assert err.msg().contains('first.apk')
		assert err.msg().contains('INSTALL_FAILED_OLDER_SDK')
		assert calls().len == 1
		return
	}
	assert false, 'install_uia2 should fail when adb install exits 1'
}

fn test_install_uia2_reports_a_failing_second_install() {
	server := os.join_path(fake_dir, 'first.apk')
	tests := os.join_path(fake_dir, 'second.apk')
	os.write_file(server, 'x')!
	os.write_file(tests, 'y')!
	script(['second.apk\t1\tINSTALL_FAILED_TEST_ONLY\\n'])
	install_uia2('emu-1', server, tests) or {
		assert err.msg().contains('second.apk')
		assert err.msg().contains('INSTALL_FAILED_TEST_ONLY')
		assert calls().len == 2
		return
	}
	assert false, 'install_uia2 should fail when the second adb install exits 1'
}

fn test_install_uia2_refuses_a_missing_apk_without_adb() {
	tests := os.join_path(fake_dir, 'second.apk')
	os.write_file(tests, 'y')!
	script([])
	install_uia2('emu-1', os.join_path(fake_dir, 'missing.apk'), tests) or {
		assert err.msg().contains('uia2_server_apk not found')
		assert calls().len == 0
		return
	}
	assert false, 'install_uia2 should refuse a missing server apk'
}

fn test_forward_port_forwards_the_same_port() {
	script([])
	forward_port('emu-1', 6790)!
	assert calls() == [['-s', 'emu-1', 'forward', 'tcp:6790', 'tcp:6790']]
}

fn test_forward_port_reports_a_failure() {
	script(['forward\t1\tcannot bind listener\\n'])
	forward_port('emu-1', 6790) or {
		assert err.msg().contains('exit 1')
		assert err.msg().contains('cannot bind listener')
		return
	}
	assert false, 'forward_port should fail when adb forward exits 1'
}

// --- wda_bridge.v ---------------------------------------------------------

fn test_command_on_path_finds_a_program_and_not_a_missing_one() {
	assert command_on_path('ios')
	assert !command_on_path('vebidor_no_such_tool_xyz')
}

fn test_boot_simulator_runs_simctl_boot_on_macos_only() {
	script([])
	boot_simulator('sim-1') or {
		assert !is_macos(), 'boot_simulator failed on macOS: ${err}'
		assert err.msg().contains('only available on macOS')
		assert all_calls().len == 0
		println('skip: the simctl boot call is only checked on macOS')
		return
	}
	assert all_calls() == [['xcrun', 'simctl', 'boot', 'sim-1']]
}

fn test_boot_simulator_accepts_an_already_booted_device() {
	if !is_macos() {
		println('skip: boot_simulator refuses before simctl off macOS')
		return
	}
	script(['simctl boot\t149\tUnable to boot device in current state: Booted\\n'])
	boot_simulator('sim-1')!
}

fn test_boot_simulator_reports_another_failure() {
	if !is_macos() {
		println('skip: boot_simulator refuses before simctl off macOS')
		return
	}
	script(['simctl boot\t148\tInvalid device: sim-1\\n'])
	boot_simulator('sim-1') or {
		assert err.msg().contains('exit 148')
		assert err.msg().contains('Invalid device: sim-1')
		return
	}
	assert false, 'boot_simulator should fail when simctl exits 148'
}

fn test_start_wda_device_installs_then_runs_wda_and_forward_on_macos() {
	ipa := os.join_path(fake_dir, 'wda runner.ipa')
	os.write_file(ipa, 'x')!
	script([])
	mut procs := start_wda_device('dev-1', ipa, 9101) or {
		assert !is_macos(), 'start_wda_device failed on macOS: ${err}'
		assert err.msg().contains('requires a macOS host')
		assert all_calls().len == 0
		println('skip: the go-ios calls are only checked on macOS')
		return
	}
	for mut p in procs {
		p.wait()
		p.close()
	}
	assert all_calls() == [['ios', 'install', '--path', ipa, '--udid', 'dev-1'],
		['ios', 'runwda', '--udid', 'dev-1'], ['ios', 'forward', '9101', '9101', '--udid', 'dev-1']]
}
