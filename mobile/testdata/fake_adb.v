module main

// fake_adb stands in for the programs that mobile/app_adb_test.v (adb, xcrun,
// go-ios) and tests/scripts_test.v (pwsh, v, adb, msedgedriver) run. Each test
// builds it once and copies it under each name. It appends the name it was
// started under (without `.exe`) and its arguments, tab-separated, as one line
// to the file FAKE_ADB_LOG, then answers from the rules in FAKE_ADB_SCRIPT: one
// rule per line,
// `<substring>\t<exit code>\t<output>`, where `\n` in the output stands for a
// line break. The first rule whose substring occurs in the space-joined
// arguments decides the output and the exit code; with no match it prints
// nothing and exits 0.
import os

fn main() {
	args := os.args[1..]
	mut name := os.file_name(os.executable())
	if name.ends_with('.exe') {
		name = name#[..-4]
	}
	log_path := os.getenv('FAKE_ADB_LOG')
	if log_path != '' {
		mut f := os.open_append(log_path) or {
			eprintln('fake adb: cannot open log ${log_path}: ${err}')
			exit(97)
		}
		mut fields := [name]
		fields << args
		f.writeln(fields.join('\t')) or { exit(97) }
		f.close()
	}
	joined := args.join(' ')
	script := os.getenv('FAKE_ADB_SCRIPT')
	if script == '' {
		return
	}
	rules := os.read_lines(script) or {
		eprintln('fake adb: cannot read script ${script}: ${err}')
		exit(98)
	}
	for rule in rules {
		parts := rule.split_nth('\t', 3)
		if parts.len != 3 || parts[0] == '' {
			continue
		}
		if joined.contains(parts[0]) {
			print(parts[2].replace('\\n', '\n'))
			exit(parts[1].int())
		}
	}
}
