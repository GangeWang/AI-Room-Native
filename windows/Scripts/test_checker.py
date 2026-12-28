from io import BytesIO
from pathlib import Path
import stat
from types import SimpleNamespace
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

from check_windows_tests import (BODY_CASES, CLIENT_CASES, EXCEPTIONS, REQUIRED, ROOT,
                                 body_required, check_baseline, check_client, check_run, compare)
from windows_offline import directory, local_spelling


class WindowsTestChecks(unittest.TestCase):
    listing = "AIROOMCoreTests.Suite/testLink\n"
    allowed = {"AIROOMCoreTests.Suite.testLink": "1314"}
    start = "Test Case 'Suite.testLink' started at 00:00\n"
    failure = '<EXPR>:0: error: Suite.testLink : threw error "Error Domain=NSCocoaErrorDomain Code=512 UserInfo={Win32Error(code: 1314)}"\n'
    failed = "Test Case 'Suite.testLink' failed (0.1 seconds)\n"
    passed = "Test Case 'Suite.testLink' passed (0.1 seconds)\n"

    def test_only_shrinking_is_allowed(self):
        header = "case\tallow\n"
        one = header + "AIROOMCoreTests.Suite.testLink\t1314\n"
        two = one + "AIROOMCoreTests.Suite.testNew\tlive\n"
        self.assertEqual(compare(one, two), self.allowed)
        self.assertEqual(compare(header, one), {})
        for current in (two, one.replace("1314", "live"), one + one.splitlines(True)[1]):
            with self.assertRaises(ValueError):
                compare(current, one)

    def test_the_initial_list_cannot_be_widened(self):
        text = (ROOT / EXCEPTIONS).read_text(encoding="utf-8")
        with self.assertRaises(ValueError):
            compare(text + "AIROOMCoreTests.Suite.testBad\t1314\n", None)

    def test_a_known_link_failure_can_pass(self):
        check_run(self.listing, self.start + self.passed, 0, self.allowed)
        check_run(self.listing, self.start + self.failure + self.failed, 1, self.allowed)

    def test_no_other_failure_or_skip_is_accepted(self):
        valid = self.start + self.failure + self.failed
        for log in (valid.replace("1314", "5"), valid + self.failure,
                    valid + "error: unrelated", valid + "Fatal error: stopped",
                    self.start + self.failed, self.start + self.failed.replace("failed", "skipped")):
            with self.subTest(log=log), self.assertRaises(ValueError):
                check_run(self.listing, log, 1 if "failed (" in log else 0, self.allowed)
        with self.assertRaises(ValueError):
            check_run(self.listing, valid, 1, {})

    def test_only_the_named_live_check_can_skip(self):
        log = self.start + self.passed.replace("passed", "skipped")
        check_run(self.listing, log, 0, {"AIROOMCoreTests.Suite.testLink": "live"})
        with self.assertRaises(ValueError):
            check_run(self.listing, log, 0, {"AIROOMCoreTests.Suite.testOther": "live"})

    def test_old_failure_name_does_not_excuse_a_new_assertion(self):
        log = self.start + self.failure + "file:5: error: Suite.testLink : XCTAssertEqual failed: 1314\n" + self.failed
        with self.assertRaises(ValueError):
            check_run(self.listing, log, 1, self.allowed)

    def test_newly_discovered_cases_must_also_run_once(self):
        listing = self.listing + "AIROOMWindowsTests.AddedTests/testNew\n"
        existing = self.start + self.passed
        extra = existing.replace("Suite.testLink", "AddedTests.testNew")
        self.assertEqual(len(check_run(listing, existing + extra, 0, {})), 2)
        for log in (existing, existing + extra + extra):
            with self.assertRaises(ValueError):
                check_run(listing, log, 0, {})

    def test_duplicate_missing_and_nonzero_runs_fail(self):
        success = self.start + self.passed
        for listing, log, code in ((self.listing, self.start, 0), (self.listing, success + success, 0),
                                   (self.listing * 2, success, 0), (self.listing, success, 1),
                                   (self.listing, self.start + self.failure + self.failed, 2)):
            with self.assertRaises(ValueError):
                check_run(listing, log, code, self.allowed)


class RequiredWindowsCases(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.text = (ROOT / REQUIRED).read_text(encoding="utf-8")
        lines = cls.text.splitlines()
        cls.header, cls.rows = lines[0], lines[1:]
        cls.names = dict(row.split("\t") for row in cls.rows)

    def test_the_complete_handoff_includes_the_windows_b_cases_and_accepts_new_tests(self):
        self.assertEqual(self.header, "case\tbaseline")
        self.assertEqual(len(self.rows), 1433)
        self.assertEqual(len(self.names), len(self.rows))
        self.assertEqual(list(self.names.values()).count("B"), 1169)
        self.assertEqual(list(self.names.values()).count("12"), 264)
        for name in self.names:
            self.assertRegex(name, r"^AIROOM\w+\.\w+\.test\w+$")
        check_baseline(self.names.keys())
        check_baseline(self.names.keys() | {"AIROOMWindowsTests.MoreTests.testSomethingNew"})

    def test_equal_counts_or_a_different_module_do_not_replace_a_required_case(self):
        for stage in ("B", "12"):
            case = next(name for name, source in self.names.items() if source == stage)
            other = "AIROOMOtherTests." + case.split(".", 1)[1]
            with self.subTest(case=case), self.assertRaises(ValueError) as problem:
                check_baseline(self.names.keys() - {case} | {other})
            self.assertIn(case, str(problem.exception))

    def test_the_reference_cannot_be_shortened_or_silently_rewritten(self):
        first, last = self.rows[0], self.rows[-1]
        for value in ("", self.text.replace(last + "\n", ""), self.text.replace(first, last),
                      self.text.replace(first, first.replace(".test", ".testChanged", 1))):
            with patch.object(Path, "read_text", return_value=value), self.assertRaisesRegex(ValueError, "list has changed"):
                check_baseline(self.names.keys())
        with patch.object(Path, "read_text", side_effect=FileNotFoundError()), self.assertRaisesRegex(ValueError, "Cannot read"):
            check_baseline(self.names.keys())
        with patch.object(Path, "read_text", return_value=self.text.replace("\n", "\r\n")):
            check_baseline(self.names.keys())


class ClientChecks(unittest.TestCase):
    @staticmethod
    def report(names, *, skipped=None, total=None):
        root = ET.Element("TestRun", xmlns="http://microsoft.com/schemas/VisualStudio/TeamTest/2010")
        results = ET.SubElement(root, "Results")
        for name in names:
            outcome = "NotExecuted" if name == skipped else "Passed"
            ET.SubElement(results, "UnitTestResult", testName=name, outcome=outcome)
        count = str(len(names))
        ET.SubElement(ET.SubElement(root, "ResultSummary"), "Counters",
                      total=total or count, executed=count, passed=count)
        return BytesIO(ET.tostring(root))

    def test_fifteen_exact_names_and_every_new_test_must_pass(self):
        self.assertEqual(check_client(self.report(CLIENT_CASES), False), 15)
        more = CLIENT_CASES | {"AIROOM.Client.Tests.NewTests.NewFeature"}
        self.assertEqual(check_client(self.report(more), False), 16)
        for missing in CLIENT_CASES:
            with self.subTest(case=missing), self.assertRaises(ValueError):
                check_client(self.report(more - {missing}), False)
        for missing in more:
            with self.subTest(skipped=missing), self.assertRaises(ValueError):
                check_client(self.report(more, skipped=missing), False)

    def test_duplicate_and_incomplete_reports_are_rejected(self):
        with self.assertRaises(ValueError):
            check_client(self.report([*CLIENT_CASES, min(CLIENT_CASES)]), False)
        with self.assertRaises(ValueError):
            check_client(self.report(CLIENT_CASES, total="16"), False)
        with self.assertRaises(ValueError):
            check_client(BytesIO(b"<TestRun>"), False)

    def test_windows_body_requires_both_real_body_tests(self):
        complete = CLIENT_CASES | BODY_CASES
        self.assertEqual(check_client(self.report(complete), True), 17)
        with self.assertRaises(ValueError):
            check_client(self.report(CLIENT_CASES), True)
        for missing in BODY_CASES:
            with self.subTest(case=missing), self.assertRaises(ValueError):
                check_client(self.report(complete - {missing}), True)

    def test_body_in_manifest_or_client_cannot_be_silently_omitted(self):
        no_body = {"products": [], "targets": []}
        self.assertFalse(body_required(no_body, False))
        with self.assertRaises(ValueError):
            body_required(no_body, True)
        for field, name in (("products", "airoom-body"), ("targets", "AIROOMBody"), ("targets", "airoom-body")):
            manifest = {**no_body, field: [{"name": name}]}
            self.assertTrue(body_required(manifest, True))
            with self.assertRaises(ValueError):
                body_required(manifest, False)


class LocalInputs(unittest.TestCase):
    def test_invalid_sources_are_rejected_before_accessing_the_drive(self):
        self.assertEqual(str(local_spelling("E:/套件 快取", "cache")), "E:\\套件 快取")
        for value in ("", "relative", "E:relative", "/path", r"\\server\share", "//server/share",
                      r"\\?\E:\path", r"\\.\drive", "file://host/cache", "https://example.invalid/feed",
                      "E:/cache;other", "E:/cache,other", "E:/cache%3Bother", "E:/cache$(source)",
                      "E:/cache@(source)", "E:/cache:stream", "E:/sub/../folder", "E:/sub./cache"):
            with self.subTest(value=value), patch("windows_offline.drive_type") as drive:
                with self.assertRaises(ValueError):
                    directory(value, "cache")
                drive.assert_not_called()

    def test_mapped_network_drives_are_rejected_before_lookup(self):
        for code in (0, 1, 4):
            with patch("windows_offline.drive_type", return_value=code), patch.object(Path, "lstat") as lookup:
                with self.assertRaises(ValueError):
                    directory("Z:/cache", "cache")
                lookup.assert_not_called()

    def test_never_descend_into_a_redirected_parent_or_accept_a_file(self):
        ordinary = SimpleNamespace(st_mode=stat.S_IFDIR, st_file_attributes=0)
        junction = SimpleNamespace(st_mode=stat.S_IFDIR, st_file_attributes=stat.FILE_ATTRIBUTE_REPARSE_POINT)
        regular = SimpleNamespace(st_mode=stat.S_IFREG, st_file_attributes=0)
        with patch("windows_offline.drive_type", return_value=3):
            for unusable in (junction, regular, FileNotFoundError()):
                with patch.object(Path, "lstat", side_effect=[ordinary, unusable]) as lookup:
                    with self.assertRaises(ValueError):
                        directory("E:/known/folder/cache", "cache")
                    self.assertEqual(lookup.call_count, 2)
