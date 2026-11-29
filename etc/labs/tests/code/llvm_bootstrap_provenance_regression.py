#!/usr/bin/env python3
"""Mocked provenance checks for the Windows LLVM source bootstrap."""
import ast
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import call

ROOT = Path(__file__).resolve().parents[4]
tree = ast.parse((ROOT / "make").read_text())
wanted = {"_WINDOWS_LLVM_REPOSITORY", "_WINDOWS_LLVM_18_1_8_COMMIT",
          "_windows_fetch_pinned_llvm_source"}
nodes = [n for n in tree.body if (isinstance(n, (ast.Assign, ast.FunctionDef))
                                  and ((isinstance(n, ast.Assign) and any(
                                      isinstance(t, ast.Name) and t.id in wanted
                                      for t in n.targets)) or
                                       (isinstance(n, ast.FunctionDef) and n.name in wanted)))]
ns = {"Path": Path, "SystemExit": SystemExit}
exec(compile(ast.Module(body=nodes, type_ignores=[]), str(ROOT / "make"), "exec"), ns)


class PinnedLLVMSource(unittest.TestCase):
    def setUp(self):
        self.commands = []
        self.remote = ns["_WINDOWS_LLVM_REPOSITORY"]
        self.commit = ns["_WINDOWS_LLVM_18_1_8_COMMIT"]
        self.fetch_result = self.commit
        self.head_result = self.commit
        self.status_output = ""
        def run(args):
            self.commands.append(args)
        def capture(args):
            self.commands.append(args)
            if args[-2:] == ["get-url", "origin"]:
                return subprocess.CompletedProcess(args, 0, self.remote + "\n", "")
            if args[-1] == "--porcelain":
                return subprocess.CompletedProcess(args, 0, self.status_output, "")
            if args[-1] == "FETCH_HEAD^{commit}":
                return subprocess.CompletedProcess(args, 0, self.fetch_result + "\n", "")
            if args[-1] == "HEAD":
                return subprocess.CompletedProcess(args, 0, self.head_result + "\n", "")
            return subprocess.CompletedProcess(args, 1, "", "unexpected command")
        ns["run"] = run
        ns["run_capture"] = capture

    def test_new_checkout_fetches_and_verifies_immutable_commit(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td) / "llvm-project"
            ns["_windows_fetch_pinned_llvm_source"](root, self.commit)
        self.assertIn(["git", "-C", str(root), "init"], self.commands)
        self.assertIn(["git", "-C", str(root), "remote", "add", "origin", self.remote], self.commands)
        self.assertIn(["git", "-C", str(root), "fetch", "--depth", "1", "origin", self.commit], self.commands)
        self.assertIn(["git", "-C", str(root), "checkout", "--detach", self.commit], self.commands)

    def test_existing_checkout_requires_expected_origin(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td) / "llvm-project"
            (root / ".git").mkdir(parents=True)
            self.remote = "https://attacker.invalid/llvm.git"
            with self.assertRaisesRegex(SystemExit, "unexpected origin"):
                ns["_windows_fetch_pinned_llvm_source"](root, self.commit)
        self.assertFalse(any("fetch" in c for c in self.commands))

    def test_existing_checkout_refuses_modified_worktree(self):
        self.status_output = " M llvm/lib/Support/Path.cpp\n"
        with tempfile.TemporaryDirectory() as td:
            root = Path(td) / "llvm-project"
            (root / ".git").mkdir(parents=True)
            with self.assertRaisesRegex(SystemExit, "modified LLVM source checkout"):
                ns["_windows_fetch_pinned_llvm_source"](root, self.commit)
        self.assertFalse(any("fetch" in c for c in self.commands))
        self.assertFalse(any(c[-2:] == ["--detach", self.commit] for c in self.commands))

    def test_rejects_mutable_or_malformed_refs(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td) / "llvm-project"
            for ref in ("llvmorg-18.1.8", "HEAD", "a" * 39, "g" * 40):
                with self.subTest(ref=ref), self.assertRaisesRegex(SystemExit, "full lowercase"):
                    ns["_windows_fetch_pinned_llvm_source"](root, ref)
        self.assertEqual(self.commands, [])

    def test_rejects_mismatched_fetched_commit(self):
        self.fetch_result = "a" * 40
        with tempfile.TemporaryDirectory() as td:
            root = Path(td) / "llvm-project"
            with self.assertRaisesRegex(SystemExit, "does not match the pinned revision"):
                ns["_windows_fetch_pinned_llvm_source"](root, self.commit)
        self.assertFalse(any(c[-2:] == ["--detach", self.commit] for c in self.commands))

    def test_rejects_mismatched_checkout_head(self):
        self.head_result = "b" * 40
        with tempfile.TemporaryDirectory() as td:
            root = Path(td) / "llvm-project"
            with self.assertRaisesRegex(SystemExit, "checkout does not match"):
                ns["_windows_fetch_pinned_llvm_source"](root, self.commit)


if __name__ == "__main__":
    unittest.main(verbosity=2)
