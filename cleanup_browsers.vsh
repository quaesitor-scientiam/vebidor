#!/usr/bin/env -S v run

import os

fn main() {
	println('\033[33mStopping orphaned Edge browser instances...\033[0m')

	// Find and kill headless/remote-debugging Edge processes
	select_orphans := "Get-Process msedge -ErrorAction SilentlyContinue | Where-Object { \$_.CommandLine -like '*--headless*' -or \$_.CommandLine -like '*--remote-debugging-port*' }"
	result := os.exec(['powershell', '-NoProfile', '-Command',
		'${select_orphans} | Measure-Object | Select-Object -ExpandProperty Count'])
	count := result.output.trim_space().int()

	if count > 0 {
		println('\033[33mFound ${count} orphaned Edge processes\033[0m')
		os.system_args(['powershell', '-NoProfile', '-Command',
			'${select_orphans} | Stop-Process -Force -ErrorAction SilentlyContinue'])
		println('\033[32m✓ Cleaned up Edge processes\033[0m')
	} else {
		println('\033[32mNo orphaned Edge processes found\033[0m')
	}

	// Warn if multiple EdgeDriver instances are running
	driver_result := os.exec(['powershell', '-NoProfile', '-Command',
		'Get-Process msedgedriver -ErrorAction SilentlyContinue | Measure-Object | Select-Object -ExpandProperty Count'])
	driver_count := driver_result.output.trim_space().int()
	if driver_count > 1 {
		println('\033[33mWarning: Multiple EdgeDriver instances found. You may want to restart EdgeDriver.\033[0m')
	}
}
