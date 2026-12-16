/// The serial verification script checks the actual child PIDs after test
/// teardown, even when the corresponding temporary directories are gone.
let recordShellPID = #"""
if [ -n "$PITASK_TEST_PID_FILE" ]; then echo "$$" >> "$PITASK_TEST_PID_FILE"; fi
"""#

let recordPythonPID = #"""
import os, signal
signal.alarm(30)
if os.environ.get("PITASK_TEST_PID_FILE"):
    with open(os.environ["PITASK_TEST_PID_FILE"], "a") as pid_file:
        print(os.getpid(), file=pid_file)
"""#
