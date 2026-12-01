"""Item 9: AT+CHLD=0 must not end the active call (static check of 0003)."""
import os, re, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
P = os.path.join(os.path.dirname(HERE), "pipewire", "1.6.11", "0003-bluez5-fp5-chld0-releases-held-waiting-only.patch")


class ChldPatchTest(unittest.TestCase):
    def setUp(self):
        self.s = open(P).read()
        self.added = "\n".join(l[1:] for l in self.s.splitlines() if l.startswith("+") and not l.startswith("+++"))
        self.removed = "\n".join(l[1:] for l in self.s.splitlines() if l.startswith("-") and not l.startswith("---"))

    def test_chld0_split_from_chld1(self):
        self.assertIn('AT+CHLD=0") || spa_strstartswith(buf, "AT+CHLD=1")', self.removed)
        m = re.search(r'"AT\+CHLD=0"\)\) \{(.*?)\} else if', self.added, re.S)
        self.assertTrue(m, "CHLD=0 branch")
        self.assertIn("mm_release_held_waiting", m.group(1))
        self.assertNotIn("mm_hangup_call", m.group(1))

    def test_chld1_still_hangs_up(self):
        self.assertIn('spa_strstartswith(buf, "AT+CHLD=1")) {', self.added)

    def test_release_only_held_or_waiting_else_error(self):
        fn = self.added[self.added.index("bool mm_release_held_waiting"):]
        fn = fn[:fn.index("return spa_steal_ptr(data), true;")]
        self.assertIn("CLCC_HELD || call_tmp->state == CLCC_WAITING", fn)
        self.assertNotIn("CLCC_ACTIVE", fn)
        self.assertIn("CMEE_OPERATION_NOT_ALLOWED", fn)

    def test_stub_when_modemmanager_disabled(self):
        self.assertIn("static inline bool mm_release_held_waiting", self.added)

    def test_log_is_number_free(self):
        for line in re.findall(r'spa_log_warn\([^;]*;', self.added, re.S):
            self.assertNotIn("number", line.lower())
            self.assertNotIn("path", line)


if __name__ == "__main__":
    unittest.main()
