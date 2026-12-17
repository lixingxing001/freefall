import asyncio
import unittest
from unittest.mock import AsyncMock

from freefall.brain.prompt import BACKGROUND_HINT
from freefall.config import Config
from freefall.server.session import EXTENDED_BACKGROUND_HINT, INDEPENDENT_HINT, NoModel, Session


class IndependentSessionTests(unittest.TestCase):
    def make_session(self, *, turns=0):
        cfg = Config(decider="local", max_turns=turns, max_seconds=45, log_sessions=False)
        session = Session(cfg, ws=object())
        self.addCleanup(session.tasks.close)
        session.capabilities = {"independent.v1"}
        session.target_app = "FixtureApp"
        session.capture_mode = "app"
        session.platform = "macos"
        session.mode = "background"
        return session

    def test_private_background_uses_independent_hint(self):
        session = self.make_session()
        brain = session.brain(planning=True, model=NoModel())
        self.assertEqual(brain.cfg.max_turns, 18)
        self.assertEqual(brain.cfg.max_seconds, 45)
        self.assertTrue(brain.cfg.background)
        self.assertTrue(brain.gate.confirmations)
        self.assertIn(INDEPENDENT_HINT, brain.hints)
        self.assertNotIn(BACKGROUND_HINT, brain.hints)
        self.assertNotIn(INDEPENDENT_HINT, session.brain(model=NoModel()).hints)

    def test_extension_negotiated_on_session_create(self):
        session = self.make_session()
        session.ws = AsyncMock()
        asyncio.run(session.create({
            "mode": "background", "modes": ["background"], "capture": "screen", "platform": "macos",
            "capabilities": ["extended-background.v1"],
        }))
        brain = session.brain(planning=True, model=NoModel())
        self.assertEqual(brain.cfg.max_turns, 18)
        self.assertEqual(brain.cfg.max_seconds, 45)
        self.assertTrue(brain.gate.confirmations)
        self.assertIn(BACKGROUND_HINT, brain.hints)
        self.assertIn(EXTENDED_BACKGROUND_HINT, brain.hints)
        self.assertNotIn(INDEPENDENT_HINT, brain.hints)

    def test_independent_hint_wins_when_both_advertised(self):
        session = self.make_session()
        session.capabilities.add("extended-background.v1")
        brain = session.brain(planning=True, model=NoModel())
        self.assertEqual(brain.cfg.max_turns, 18)
        self.assertIn(INDEPENDENT_HINT, brain.hints)
        self.assertNotIn(EXTENDED_BACKGROUND_HINT, brain.hints)
        self.assertNotIn(BACKGROUND_HINT, brain.hints)

    def test_macos_extension_not_used_elsewhere(self):
        for attr, value in (
            ("mode", "drive"), ("mode", "guide"), ("mode", "dry-run"),
            ("platform", "linux"), ("platform", "windows"), ("local", True),
        ):
            with self.subTest(attr=attr, value=value):
                session = self.make_session()
                session.capabilities = {"extended-background.v1"}
                setattr(session, attr, value)
                brain = session.brain(planning=True, model=NoModel())
                self.assertEqual(brain.cfg.max_turns, session.cfg.turns_for(session.mode))
                self.assertNotIn(EXTENDED_BACKGROUND_HINT, brain.hints)

    def test_explicit_turn_limit_wins(self):
        for limit in (3, 20):
            for capability in ("extended-background.v1", "independent.v1"):
                with self.subTest(limit=limit, capability=capability):
                    session = self.make_session(turns=limit)
                    session.capabilities = {capability}
                    brain = session.brain(planning=True, model=NoModel())
                    self.assertEqual(brain.cfg.max_turns, limit)

    def test_no_independent_behavior_without_all_conditions(self):
        for attr, value in (
            ("mode", "drive"), ("mode", "guide"), ("mode", "dry-run"),
            ("capture_mode", "screen"), ("target_app", None), ("capabilities", set()), ("local", True),
        ):
            with self.subTest(attr=attr, value=value):
                session = self.make_session()
                setattr(session, attr, value)
                brain = session.brain(planning=True, model=NoModel())
                self.assertEqual(brain.cfg.max_turns, session.cfg.turns_for(session.mode))
                self.assertNotIn(INDEPENDENT_HINT, brain.hints)
                if attr == "capabilities":
                    self.assertIn(BACKGROUND_HINT, brain.hints)


if __name__ == "__main__":
    unittest.main()
