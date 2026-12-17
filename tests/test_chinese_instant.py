import unittest

from freefall.instant import _ZH_SHORTCUTS, match


class ChineseInstantTests(unittest.TestCase):
    def test_shortcuts_use_existing_intents(self):
        for cn, en in _ZH_SHORTCUTS.items():
            with self.subTest(cn=cn):
                options = dict(app="Safari", platform="macos", last_scroll=(5.0, 0, -3), now=6.0)
                self.assertIsNotNone(match(en, **options))
                self.assertEqual(match(cn + "。", **options), match(en, **options))

    def test_ambiguous_requests_are_not_shortcuts(self):
        for phrase in ("不要往下滑", "放大然后发送", "继续", "往下滑？", "输入往下滑", "刷新页面"):
            self.assertIsNone(match(phrase, app="Finder"))


if __name__ == "__main__":
    unittest.main()
