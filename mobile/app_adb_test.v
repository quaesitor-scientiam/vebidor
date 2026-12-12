module mobile

import os

// Offline tests for the Android paths of app.v. testsuite_begin builds
// testdata/fake_adb.v into a temporary folder and puts that folder first on
// PATH, so detect_adb finds the fake and every adb call in app.v runs it. The
// fake logs each argument vector and answers from a per-test script (see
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

// calls returns each logged adb invocation as its argument list.
fn calls() [][]string {
	lines := os.read_lines(fake_log) or { return [][]string{} }
	return lines.map(it.split('\t'))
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
	assert calls() == [['-s', 'emu-1', 'devices']]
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
