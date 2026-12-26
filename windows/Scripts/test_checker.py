import unittest

from check_windows_tests import EXCEPTIONS, ROOT, check_run, compare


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

    def test_duplicate_missing_and_nonzero_runs_fail(self):
        success = self.start + self.passed
        for listing, log, code in ((self.listing, self.start, 0), (self.listing, success + success, 0),
                                   (self.listing * 2, success, 0), (self.listing, success, 1),
                                   (self.listing, self.start + self.failure + self.failed, 2)):
            with self.assertRaises(ValueError):
                check_run(listing, log, code, self.allowed)
