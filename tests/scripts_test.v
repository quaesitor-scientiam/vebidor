module main

import net
import os

// Offline tests for the process calls of the programs in tools/ and of the
// root .vsh scripts. testsuite_begin builds mobile/testdata/fake_adb.v once
// and copies it as every program those calls name (pwsh, v, adb, msedgedriver),
// and as powershell, which none should call, into a temporary folder put first
// on PATH. The fake logs the name it ran under and its arguments, and answers
// from a per-test script.
//
// The two programs in tools/ both define `main`, so no test can be compiled
// beside them. Each is copied into a temporary folder with its `fn main()`
// renamed, next to a small harness that calls the function under test; the
// tool's own source is compiled unchanged otherwise. In the copy of
// start_edgedriver.v the last fallback is replaced too (see edge_stubs). The
// .vsh scripts are built and run whole, but for the address the two runners
// check (see runner).

const repo = os.dir(@DIR)
const work = os.join_path(os.vtmp_dir(), 'vebidor_scripts_test_${os.getpid()}')
const bin = os.join_path(work, 'bin')
const fake_log = os.join_path(work, 'calls.log')
const fake_script = os.join_path(work, 'script.tsv')
const programs = ['powershell', 'pwsh', 'v', 'adb', 'msedgedriver']

// The filter cleanup_browsers.vsh passes to PowerShell, as written there.
const flagged_filter = "Get-Process msedge -ErrorAction SilentlyContinue | Where-Object { \$_.CommandLine -like '*--headless*' -or \$_.CommandLine -like '*--remote-debugging-port*' }"

fn exe_name(name string) string {
	$if windows {
		return name + '.exe'
	}
	return name
}

// build compiles `src` to `out`. V runs a `.vsh` as soon as it is built, so a
// script is built from a `.v` copy of itself instead.
fn build(out string, src string) {
	mut from := src
	if src.ends_with('.vsh') {
		from = os.join_path(work, os.file_name(src).all_before_last('.') + '_script.v')
		os.cp(src, from) or { panic(err) }
	}
	r := os.exec([@VEXE, '-w', '-o', out, from])
	if r.exit_code != 0 {
		panic('building ${src} failed: ${r.output}')
	}
}

// harness copies the tool at `tool` (relative to the repo) into its own
// folder with `fn main()` renamed, adds `harness_src` as the new main, and
// builds it. Each key of `stubs` is a line that occurs once in the tool and is
// replaced by its value. It returns the program's path.
fn harness(tool string, harness_src string, stubs map[string]string) string {
	mut src := os.read_file(os.join_path(repo, tool)) or { panic(err) }
	for line, stub in stubs {
		assert src.count(line) == 1, '${tool}: expected exactly one `${line}`'
		src = src.replace(line, stub)
	}
	needle := '\nfn main() {'
	assert src.count(needle) == 1, '${tool}: expected exactly one `fn main()`'
	dir := os.join_path(work, os.file_name(tool).all_before('.'))
	os.mkdir_all(dir) or { panic(err) }
	os.write_file(os.join_path(dir, os.file_name(tool)), src.replace(needle, '\nfn tool_main() {')) or {
		panic(err)
	}
	os.write_file(os.join_path(dir, 'zz_harness.v'), harness_src) or { panic(err) }
	out := os.join_path(work, exe_name(os.file_name(dir) + '_harness'))
	build(out, dir)
	return out
}

fn testsuite_begin() {
	os.rmdir_all(work) or {}
	os.mkdir_all(bin) or { panic(err) }
	// The fakes and harnesses are separate programs: keep the outer VFLAGS
	// out of their builds.
	os.unsetenv('VFLAGS')
	fake := os.join_path(work, exe_name('fake'))
	build(fake, os.join_path(repo, 'mobile', 'testdata', 'fake_adb.v'))
	for name in programs {
		dst := os.join_path(bin, exe_name(name))
		os.cp(fake, dst) or { panic(err) }
		$if !windows {
			os.chmod(dst, 0o755) or { panic(err) }
		}
	}
	// codegen.v imports vebidor.*; build it against a fresh copy of this
	// checkout, not whatever ~/.vmodules holds.
	vm := os.join_path(work, 'vmodules', 'vebidor')
	os.mkdir_all(vm) or { panic(err) }
	for item in ['webdriver', 'mobile'] {
		os.cp_all(os.join_path(repo, item), os.join_path(vm, item), true) or { panic(err) }
	}
	for item in ['v.mod', 'vebidor.v'] {
		os.cp(os.join_path(repo, item), os.join_path(vm, item)) or { panic(err) }
	}
	os.setenv('VMODULES', os.join_path(work, 'vmodules'), true)
	os.setenv('PATH', bin + os.path_delimiter + os.getenv('PATH'), true)
	os.setenv('FAKE_ADB_LOG', fake_log, true)
	os.setenv('FAKE_ADB_SCRIPT', fake_script, true)
}

fn testsuite_end() {
	os.rmdir_all(work) or {}
}

// run resets the call log, writes the fake's rules, and runs `argv`.
fn run(argv []string, rules []string) os.Result {
	os.rm(fake_log) or {}
	os.write_file(fake_script, rules.join('\n') + '\n') or { panic(err) }
	return os.exec(argv)
}

// calls returns every logged invocation of a fake, program name first.
fn calls() [][]string {
	lines := os.read_lines(fake_log) or { return [][]string{} }
	return lines.map(it.split('\t'))
}

// --- tools/start_edgedriver.v ----------------------------------------------

const edge_harness = 'module main

import os

fn main() {
	if os.getenv("HARNESS_MODE") == "driver" {
		v := get_edgedriver_version(os.getenv("HARNESS_DRIVER")) or { "none" }
		println("driver=" + v)
	} else {
		v := get_edge_version() or { "none" }
		println("edge=" + v)
	}
}
'

// try_edge_version_fallback looks only at two fixed `C:\Program Files...`
// paths, and on Windows it would run the real Edge. The copy under test gets
// this stand-in, whose answer shows that both registry keys were turned down.
const edge_stubs = {
	'fn try_edge_version_fallback() ?string {': 'fn try_edge_version_fallback() ?string {
	return "fallback"
}

fn real_edge_version_fallback() ?string {'
}

const hkcu = "(Get-ItemProperty -Path 'HKCU:\\SOFTWARE\\Microsoft\\Edge\\BLBeacon' -ErrorAction SilentlyContinue).version"
const hklm = "(Get-ItemProperty -Path 'HKLM:\\SOFTWARE\\Microsoft\\Edge\\BLBeacon' -ErrorAction SilentlyContinue).version"

fn edge(rules []string) (string, [][]string) {
	exe := edge_exe()
	os.setenv('HARNESS_MODE', 'edge', true)
	r := run([exe], rules)
	assert r.exit_code == 0, r.output
	return r.output.trim_space(), calls()
}

fn driver(path string, rules []string) (string, [][]string) {
	exe := edge_exe()
	os.setenv('HARNESS_MODE', 'driver', true)
	os.setenv('HARNESS_DRIVER', path, true)
	r := run([exe], rules)
	assert r.exit_code == 0, r.output
	return r.output.trim_space(), calls()
}

fn edge_exe() string {
	exe := os.join_path(work, exe_name('start_edgedriver_harness'))
	if !os.exists(exe) {
		harness('tools/start_edgedriver.v', edge_harness, edge_stubs)
	}
	return exe
}

fn test_edge_version_from_the_user_registry_key() {
	out, c := edge(['HKCU:\t0\t150.0.4078.83\\n'])
	assert out == 'edge=150.0.4078.83'
	assert c == [['pwsh', '-NoProfile', '-Command', hkcu]]
}

fn test_edge_version_falls_back_to_the_machine_key_when_the_user_key_is_empty() {
	out, c := edge(['HKCU:\t0\t\\n', 'HKLM:\t0\t151.0.1.2\\n'])
	assert out == 'edge=151.0.1.2'
	assert c == [['pwsh', '-NoProfile', '-Command', hkcu], ['pwsh', '-NoProfile', '-Command', hklm]]
}

fn test_edge_version_ignores_the_user_key_when_pwsh_fails() {
	out, c := edge(['HKCU:\t1\t150.0.4078.83\\n', 'HKLM:\t0\t151.0.1.2\\n'])
	assert out == 'edge=151.0.1.2'
	assert c.len == 2
}

fn test_edge_version_rejects_a_user_key_that_is_not_a_version() {
	for bad in ['abc.def.ghi', '150.0', 'Edge'] {
		out, c := edge(['HKCU:\t0\t${bad}\\n', 'HKLM:\t0\t151.0.1.2\\n'])
		assert out == 'edge=151.0.1.2', bad
		assert c.len == 2, bad
	}
}

fn test_edge_version_ignores_the_machine_key_when_pwsh_fails() {
	out, c := edge(['HKCU:\t0\t\\n', 'HKLM:\t1\t151.0.1.2\\n'])
	assert out == 'edge=fallback'
	assert c.len == 2
}

fn test_edge_version_rejects_a_machine_key_that_is_not_a_version() {
	for bad in ['abc.def.ghi', '151.0', 'Edge'] {
		out, _ := edge(['HKCU:\t0\t\\n', 'HKLM:\t0\t${bad}\\n'])
		assert out == 'edge=fallback', bad
	}
}

fn test_driver_version_from_the_webdriver_banner() {
	path := os.join_path(bin, exe_name('msedgedriver'))
	out, c := driver(path, ['--version\t0\tMicrosoft Edge WebDriver 141.0.3537.57 (abc123)\\n'])
	assert out == 'driver=141.0.3537.57'
	assert c == [['msedgedriver', '--version']]
}

fn test_driver_version_drops_a_trailing_parenthesis() {
	path := os.join_path(bin, exe_name('msedgedriver'))
	out, _ := driver(path, ['--version\t0\tMSEdgeDriver 131.0.2903.112)\\n'])
	assert out == 'driver=131.0.2903.112'
}

fn test_driver_version_is_none_when_the_driver_fails() {
	path := os.join_path(bin, exe_name('msedgedriver'))
	out, _ := driver(path, ['--version\t1\tMSEdgeDriver 131.0.2903.112\\n'])
	assert out == 'driver=none'
}

fn test_driver_version_is_none_without_a_version_in_the_output() {
	path := os.join_path(bin, exe_name('msedgedriver'))
	out, _ := driver(path, ['--version\t0\tMSEdgeDriver beta (dev)\\n'])
	assert out == 'driver=none'
}

fn test_driver_version_skips_tokens_that_only_look_like_versions() {
	// `2.0` has too few parts and `v.1.2` does not start with a digit.
	path := os.join_path(bin, exe_name('msedgedriver'))
	out, _ := driver(path, ['--version\t0\tDriver 2.0 v.1.2 131.0.2903.112\\n'])
	assert out == 'driver=131.0.2903.112'
}

fn test_driver_version_runs_a_driver_in_a_folder_with_a_space() {
	dir := os.join_path(work, 'edge driver dir')
	os.mkdir_all(dir)!
	path := os.join_path(dir, exe_name('msedgedriver'))
	os.cp(os.join_path(bin, exe_name('msedgedriver')), path)!
	$if !windows {
		os.chmod(path, 0o755)!
	}
	out, c := driver(path, ['--version\t0\tMSEdgeDriver 131.0.2903.112\\n'])
	assert out == 'driver=131.0.2903.112'
	assert c == [['msedgedriver', '--version']]
}

// --- tools/codegen.v ---------------------------------------------------------

const codegen_harness = 'module main

fn main() {
	println("device=[" + first_adb_device() + "]")
}
'

fn first_device(rules []string) (string, [][]string) {
	exe := os.join_path(work, exe_name('codegen_harness'))
	if !os.exists(exe) {
		harness('tools/codegen.v', codegen_harness, {})
	}
	r := run([exe], rules)
	assert r.exit_code == 0, r.output
	return r.output.trim_space(), calls()
}

fn test_first_adb_device_returns_the_first_ready_device() {
	out, c := first_device(['devices\t0\tList of devices attached\\nemulator-5554\tdevice\\nR58M\tdevice\\n'])
	assert out == 'device=[emulator-5554]'
	assert c == [['adb', 'devices']]
}

fn test_first_adb_device_skips_devices_that_are_not_ready() {
	out, _ := first_device(['devices\t0\tList of devices attached\\nabc\toffline\\nxyz\tunauthorized\\nR58M\tdevice\\n'])
	assert out == 'device=[R58M]'
}

fn test_first_adb_device_is_empty_with_no_device() {
	out, _ := first_device(['devices\t0\tList of devices attached\\n\\n'])
	assert out == 'device=[]'
}

fn test_first_adb_device_is_empty_when_adb_fails() {
	out, _ := first_device(['devices\t1\temulator-5554\tdevice\\n'])
	assert out == 'device=[]'
}

// --- cleanup_browsers.vsh ----------------------------------------------------

fn cleanup(rules []string) (os.Result, [][]string) {
	exe := os.join_path(work, exe_name('cleanup_browsers'))
	if !os.exists(exe) {
		build(exe, os.join_path(repo, 'cleanup_browsers.vsh'))
	}
	r := run([exe], rules)
	return r, calls()
}

// pwsh exits 1 after a count of no processes at all, so each command ends
// with `exit 0` and the script reads its answer from the number it prints.
const count_query = flagged_filter + ' | Measure-Object | Select-Object -ExpandProperty Count; exit 0'
const stop_query = '\$p = @(' + flagged_filter +
	'); \$p | Stop-Process -Force -ErrorAction SilentlyContinue; \$p | Wait-Process -Timeout 5 -ErrorAction SilentlyContinue; @(\$p | Where-Object { -not \$_.HasExited }).Count; exit 0'
const driver_query = 'Get-Process msedgedriver -ErrorAction SilentlyContinue | Measure-Object | Select-Object -ExpandProperty Count; exit 0'

fn test_cleanup_with_nothing_to_stop_only_counts() {
	r, c := cleanup(['Get-Process msedge -E\t0\t0\\n', 'msedgedriver\t0\t0\\n'])
	assert r.exit_code == 0
	assert r.output.contains('No Edge processes with those flags found')
	assert c == [['pwsh', '-NoProfile', '-Command', count_query],
		['pwsh', '-NoProfile', '-Command', driver_query]]
}

fn test_cleanup_stops_what_it_counted() {
	r, c := cleanup(['Stop-Process\t0\t0\\n', 'Get-Process msedge -E\t0\t1\\n', 'msedgedriver\t0\t1\\n'])
	assert r.exit_code == 0
	assert r.output.contains('Found 1 of them')
	assert r.output.contains('Stopped')
	assert c == [['pwsh', '-NoProfile', '-Command', count_query],
		['pwsh', '-NoProfile', '-Command', stop_query],
		['pwsh', '-NoProfile', '-Command', driver_query]]
	assert !r.output.contains('Multiple EdgeDriver')
}

fn test_cleanup_fails_when_a_process_is_still_running_after_the_stop() {
	r, c := cleanup(['Stop-Process\t0\t1\\n', 'Get-Process msedge -E\t0\t3\\n'])
	assert r.exit_code == 1
	assert r.output.contains('1 of them could not be stopped')
	assert !r.output.contains('Stopped')
	assert c.len == 2
}

fn test_cleanup_warns_about_several_drivers() {
	r, _ := cleanup(['Get-Process msedge -E\t0\t0\\n', 'msedgedriver\t0\t2\\n'])
	assert r.exit_code == 0
	assert r.output.contains('Multiple EdgeDriver instances found')
}

fn test_cleanup_fails_when_the_flagged_count_fails() {
	r, c := cleanup(['Get-Process msedge -E\t1\t0\\n'])
	assert r.exit_code == 1
	assert r.output.contains('pwsh failed')
	assert !r.output.contains('No Edge processes')
	assert c == [['pwsh', '-NoProfile', '-Command', count_query]]
}

fn test_cleanup_fails_when_the_stop_command_fails() {
	// 2 as well as 1: any exit code but 0 is a failure.
	for code in [1, 2] {
		r, c := cleanup(['Stop-Process\t${code}\t0\\n', 'Get-Process msedge -E\t0\t1\\n'])
		assert r.exit_code == 1, code.str()
		assert r.output.contains('pwsh failed'), code.str()
		assert !r.output.contains('Stopped'), code.str()
		assert c.len == 2, code.str()
	}
}

fn test_cleanup_fails_when_the_driver_count_fails() {
	r, c := cleanup(['Get-Process msedge -E\t0\t0\\n', 'msedgedriver\t1\tdriver count broke\\n'])
	assert r.exit_code == 1
	assert r.output.contains('driver count broke')
	assert c.len == 2
}

fn test_cleanup_fails_when_the_count_is_not_a_number() {
	// Nothing, a message alone, a message before or after the number.
	for answer in ['', 'some error\\n', 'a notice\\n3\\n', '3\\na notice\\n', '-1\\n'] {
		r, c := cleanup(['Get-Process msedge -E\t0\t${answer}'])
		assert r.exit_code == 1, answer
		assert r.output.contains('pwsh failed'), answer
		assert !r.output.contains('No Edge processes'), answer
		assert c.len == 1, answer
	}
}

fn test_cleanup_writes_its_error_to_stderr() {
	cleanup([]) // builds the script
	os.write_file(fake_script, 'Get-Process msedge -E\t1\tcount broke\\n\n')!
	mut p := os.new_process(os.join_path(work, exe_name('cleanup_browsers')))
	p.set_redirect_stdio()
	p.run()
	out := p.stdout_slurp()
	err := p.stderr_slurp()
	p.wait()
	p.close()
	assert p.code == 1
	assert err.contains('count broke')
	assert !out.contains('count broke')
}

fn test_cleanup_fails_when_pwsh_is_not_installed() {
	cleanup([]) // builds the script while PATH is still whole
	empty := os.join_path(work, 'empty')
	os.mkdir_all(empty)!
	path := os.getenv('PATH')
	os.setenv('PATH', empty, true)
	r, c := cleanup([])
	os.setenv('PATH', path, true)
	assert r.exit_code == 1
	assert r.output.contains('pwsh failed')
	assert !r.output.contains('No Edge processes')
	assert c == [][]string{}
}

// --- run_tests.vsh and run_quick_tests.vsh -----------------------------------

// runner builds and runs one of the runner scripts. They first check that
// something listens on port 9515. Only one program can hold that port, so the
// copy under test reads the address from RUNNER_TEST_ADDR instead, and every
// call listens on a free port of its own.
fn runner(script string, rules []string) (os.Result, [][]string) {
	exe := os.join_path(work, exe_name(script.all_before('.')))
	if !os.exists(exe) {
		src := os.read_file(os.join_path(repo, script)) or { panic(err) }
		address := "'localhost:9515'"
		assert src.count(address) == 1, '${script}: expected exactly one ${address}'
		copy := os.join_path(work, script.all_before('.') + '_script.v')
		os.write_file(copy, src.replace(address, "os.getenv('RUNNER_TEST_ADDR')")) or { panic(err) }
		build(exe, copy)
	}
	mut l := net.listen_tcp(.ip, '127.0.0.1:0') or { panic(err) }
	defer {
		l.close() or {}
	}
	addr := l.addr() or { panic(err) }
	os.setenv('RUNNER_TEST_ADDR', addr.str(), true)
	r := run([exe], rules)
	return r, calls()
}

fn test_run_tests_runs_unit_then_integration_tests() {
	r, c := runner('run_tests.vsh', [])
	assert r.exit_code == 0, r.output
	assert c == [['v', 'test', 'webdriver/'], ['v', 'test', 'integration_test.v']]
}

fn test_run_tests_stops_when_the_unit_tests_fail() {
	r, c := runner('run_tests.vsh', ['webdriver/\t1\t'])
	assert r.exit_code == 1
	assert r.output.contains('Unit tests failed')
	assert c == [['v', 'test', 'webdriver/']]
}

fn test_run_tests_fails_when_the_integration_tests_fail() {
	r, c := runner('run_tests.vsh', ['integration_test.v\t1\t'])
	assert r.exit_code == 1
	assert r.output.contains('Integration tests failed')
	assert c.len == 2
}

fn test_run_quick_tests_runs_quick_tests_then_cleanup() {
	r, c := runner('run_quick_tests.vsh', [])
	assert r.exit_code == 0, r.output
	assert c == [['v', 'test', 'webdriver/quick_test.v'], ['v', 'run', 'cleanup_browsers.vsh']]
}

fn test_run_quick_tests_skips_cleanup_when_the_tests_fail() {
	r, c := runner('run_quick_tests.vsh', ['quick_test.v\t1\t'])
	assert r.exit_code == 1
	assert r.output.contains('Tests failed')
	assert c == [['v', 'test', 'webdriver/quick_test.v']]
}

fn test_run_quick_tests_fails_when_the_cleanup_fails() {
	r, c := runner('run_quick_tests.vsh', ['cleanup_browsers.vsh\t1\t'])
	assert r.exit_code == 1
	assert r.output.contains('Cleanup failed')
	assert c.len == 2
}
