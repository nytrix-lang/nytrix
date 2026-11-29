#!/usr/bin/env python3
"""Exercise build command boundaries without installing anything."""
import ast
import os
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import Mock

ROOT = Path(__file__).resolve().parents[4]
# Extract only these helpers: importing the launcher would initialize its UI
# and environment, neither of which is needed for command-boundary tests.
tree = ast.parse((ROOT / "make").read_text())
names = {"run_capture", "run", "_windows_cmd_exists",
         "_windows_run_install", "_windows_install_deps", "apt_best_llvm_ver"}
ns = dict(ROOT=ROOT, subprocess=subprocess, os=os)
exec(compile(ast.Module(body=[n for n in tree.body
                             if isinstance(n, ast.FunctionDef) and n.name in names],
                        type_ignores=[]), str(ROOT / "make"), "exec"), ns)


class BuildCommandBoundary(unittest.TestCase):
    def setUp(self):
        self.env = ns.copy()

    def tearDown(self):
        ns.clear()
        ns.update(self.env)

    def test_direct_argument(self):
        payload = "literal & echo not-a-command | more"
        result = ns["run_capture"]([sys.executable, "-c",
                                   "import sys; print(sys.argv[1])", payload])
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout.rstrip(), payload)
        for name in ("run", "run_capture"):
            with self.assertRaises(TypeError):
                ns[name]("echo unsafe")
            with self.assertRaises(TypeError):
                ns[name]([])

    def test_installer_fallback(self):
        ns["_windows_cmd_exists"] = lambda name: name == "ninja"
        calls = []
        def capture(args):
            calls.append(args)
            return subprocess.CompletedProcess(args, 127 if args[0] == "choco" else 0,
                                               "", "")
        ns["run_capture"] = capture
        ns["_windows_install_deps"](["cmake", "ninja", "llvm", "git"])
        self.assertEqual([x[0] for x in calls], ["choco", "winget"] * 3)
        self.assertEqual([x[4] for x in calls if x[0] == "winget"],
                         ["LLVM.LLVM", "Kitware.CMake", "Git.Git"])

    def test_both_installers_fail(self):
        ns["_windows_cmd_exists"] = lambda _: False
        ns["run_capture"] = lambda args: subprocess.CompletedProcess(args, 1, "", "")
        with self.assertRaises(SystemExit):
            ns["_windows_install_deps"](["git"])

    def test_where_missing(self):
        ns["host_os"] = lambda: "windows"
        ns["run_capture"] = Mock(return_value=subprocess.CompletedProcess([], 127, "", ""))
        self.assertFalse(ns["_windows_cmd_exists"]("clang"))
        ns["run_capture"].assert_called_once_with(["where.exe", "clang"])


if __name__ == "__main__":
    unittest.main()
