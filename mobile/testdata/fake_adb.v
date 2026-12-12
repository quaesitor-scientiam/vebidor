module main

// fake_adb stands in for adb in mobile/app_adb_test.v. It appends its
// arguments, tab-separated, as one line to the file FAKE_ADB_LOG, then
// answers from the rules in FAKE_ADB_SCRIPT: one rule per line,
// `<substring>\t<exit code>\t<output>`, where `\n` in the output stands for a
// line break. The first rule whose substring occurs in the space-joined
// arguments decides the output and the exit code; with no match it prints
// nothing and exits 0.
import os

fn main() {
	args := os.args[1..]
	log_path := os.getenv('FAKE_ADB_LOG')
	if log_path != '' {
		mut f := os.open_append(log_path) or {
			eprintln('fake adb: cannot open log ${log_path}: ${err}')
			exit(97)
		}
		f.writeln(args.join('\t')) or { exit(97) }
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
