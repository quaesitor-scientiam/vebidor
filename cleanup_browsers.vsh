#!/usr/bin/env -S v run

import os

// fail prints `detail` as an error and exits with code 1.
fn fail(detail string) {
	eprintln('\033[31m❌ ${detail}\033[0m')
	exit(1)
}

// pwsh_number runs `command` in pwsh and returns the number it prints. It
// fails when pwsh is missing or returns an error, and when the output is
// anything but one number, so none of these is read as a count of 0.
// pwsh exits with 1 when a named program is not running at all, so every
// command ends with `exit 0`.
fn pwsh_number(command string) int {
	result := os.exec(['pwsh', '-NoProfile', '-Command', '${command}; exit 0'])
	text := result.output.trim_space()
	if result.exit_code != 0 || text == '' || !text.bytes().all(it.is_digit()) {
		fail('pwsh failed (exit code ${result.exit_code}): ${text}')
	}
	return text.int()
}

fn main() {
	println('\033[33mStopping Edge processes started with --headless or --remote-debugging-port...\033[0m')

	// The flags are all there is to go by: a browser another test run or a
	// debugging session is still using has them too, and is stopped as well. A
	// process whose command line pwsh may not read is not found.
	flagged := "Get-Process msedge -ErrorAction SilentlyContinue | Where-Object { \$_.CommandLine -like '*--headless*' -or \$_.CommandLine -like '*--remote-debugging-port*' }"
	found := pwsh_number('${flagged} | Measure-Object | Select-Object -ExpandProperty Count')

	if found > 0 {
		println('\033[33mFound ${found} of them\033[0m')
		// Stop them, wait for them to end, and count those that did not.
		left := pwsh_number('\$p = @(${flagged}); \$p | Stop-Process -Force -ErrorAction SilentlyContinue; \$p | Wait-Process -Timeout 5 -ErrorAction SilentlyContinue; @(\$p | Where-Object { -not \$_.HasExited }).Count')
		if left > 0 {
			fail('${left} of them could not be stopped')
		}
		println('\033[32m✓ Stopped\033[0m')
	} else {
		println('\033[32mNo Edge processes with those flags found\033[0m')
	}

	// Warn if multiple EdgeDriver instances are running
	if pwsh_number('Get-Process msedgedriver -ErrorAction SilentlyContinue | Measure-Object | Select-Object -ExpandProperty Count') > 1 {
		println('\033[33mWarning: Multiple EdgeDriver instances found. You may want to restart EdgeDriver.\033[0m')
	}
}
