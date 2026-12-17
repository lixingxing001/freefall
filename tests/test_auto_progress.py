"""Offline planner, frame and wire fixtures. No real input or remote calls."""
import asyncio
import unittest
from contextlib import nullcontext
from unittest.mock import AsyncMock, Mock, patch

from freefall.act.executor import ExecResult
from freefall.config import Config
from freefall.safety.gate import Verdict
from freefall.server.session import NoModel, Session
from freefall.types import Frame


class Planner:
    name = "fixture"

    def __init__(self, lines):
        self.lines = iter(lines)
        self.contexts = []

    async def stream(self, messages, **kwargs):
        self.contexts.append(messages[-1].content)
        yield next(self.lines) + "\n"


class AutoProgressTests(unittest.IsolatedAsyncioTestCase):
    def session(self, **limits):
        s = Session(Config(decider="local", log_sessions=False, **limits), ws=object())
        self.addCleanup(s.tasks.close)
        s.capabilities = {"auto-progress.v1", "extended-background.v1"}
        s.mode = "background"
        s.platform = "macos"
        s.emit = AsyncMock()
        return s

    def fixture(self, lines, *, changed=True, mode="background", **limits):
        s = self.session(**limits)
        s.mode = mode
        b = s.brain(planning=True, model=Planner(lines))
        b.cfg.early_done_threshold = None
        b.cfg.replan_check = False
        b.ground_target = AsyncMock()
        b.acting = Mock(return_value=nullcontext())
        b._verify_done = AsyncMock(return_value=1.0)
        b._idle_backoff = AsyncMock()
        b._inspect = Mock()
        b.ring.wait_change_after = AsyncMock(return_value=None)
        b.gate.assess = AsyncMock(return_value=Verdict("allow"))
        b.ring.push(Frame(b"", 500, 500, 0))

        async def execute(cmd, frame):
            s.clock.t0_mono -= 3  # simulate slow calls without real delays
            b.ring.push(Frame(b"", 500, 500, s.clock.now(), changed=changed))
            return ExecResult(cmd)

        b.executor.execute = AsyncMock(side_effect=execute)
        return s, b

    def test_negotiation_and_limits(self):
        s = self.session()
        for mode in ("background", "drive", "independent"):
            s.mode = mode
            if mode == "independent":
                s.mode, s.capture_mode, s.target_app = "background", "app", "Fixture"
                s.capabilities = {"independent.v1", "auto-progress.v1"}
            b = s.brain(planning=True, model=NoModel())
            self.assertIsNone(b.cfg.max_turns)
            self.assertIsNone(b.cfg.max_seconds)
            self.assertTrue(b.gate.confirmations)
        for attr, value in (
            ("mode", "dry-run"), ("mode", "guide"), ("platform", "linux"),
            ("platform", "windows"), ("local", True), ("capabilities", set()),
        ):
            s = self.session()
            setattr(s, attr, value)
            cfg = s.brain(planning=True, model=NoModel()).cfg
            self.assertIsNotNone(cfg.max_turns)
            self.assertEqual(cfg.max_seconds, 120)
        self.assertEqual(self.session().brain(model=NoModel()).cfg.max_seconds, 120)
        s = self.session(named=frozenset({"max_seconds"}))
        self.assertEqual(s.brain(planning=True, model=NoModel()).cfg.max_seconds, 120)

    async def test_beyond_60_turns_and_120_seconds_without_replay(self):
        lines = [f"drag 10 20 {i} 30" for i in range(1, 66)] + ['done "ok"']
        for mode in ("background", "drive"):
            s, b = self.fixture(lines, mode=mode)
            result = await b.run("draw")
            self.assertEqual((result.status, result.turns), ("done", 66), result.error)
            self.assertGreater(s.clock.now(), 120)
            self.assertEqual([a.args[0].raw for a in b.executor.execute.await_args_list], lines)
            self.assertIn("Turn 66.", b.provider.contexts[-1])
            self.assertNotIn("Turn 66 of", b.provider.contexts[-1])
            b._idle_backoff.assert_not_awaited()

    async def test_idle_retry_rechecks_and_resets_after_visible_drag(self):
        idle = ["inspect 10 20 50 50", "move 20 50", "wait 100"]
        lines = idle * 3 + ["drag 10 20 30 40"] + idle + ['done "ok"']
        _, b = self.fixture(lines)
        result = await b.run("draw")
        self.assertEqual(result.status, "done", result.error)
        self.assertIn("change strategy", b.provider.contexts[3])
        self.assertIn("change strategy", b.provider.contexts[8])
        self.assertNotIn("change strategy", b.provider.contexts[10])
        self.assertEqual([a.args[0] for a in b._idle_backoff.await_args_list], [0.5, 1, 2, 4, 8, 8, 8, 0.5])

    async def test_backoff_responds_to_kill_switch(self):
        _, b = self.fixture([])
        del b._idle_backoff
        async with asyncio.timeout(1):
            waiter = asyncio.create_task(b._idle_backoff(8))
            await asyncio.sleep(0)
            b.killswitch.trigger("user stop")
            await waiter

    async def test_missing_verification_never_replays_action(self):
        _, b = self.fixture(['drag 10 20 30 40', 'done "ok"'])
        b._verify_done.return_value = None
        result = await b.run("draw")
        self.assertEqual(result.status, "unverified", result.error)
        self.assertEqual(b.executor.execute.await_count, 2)

    async def test_user_limits_are_preserved(self):
        _, b = self.fixture(["wait 100"] * 5, max_turns=2)
        self.assertEqual((await b.run("wait")).status, "max_turns")
        self.assertIn("Turn 2 of 2", b.provider.contexts[-1])
        _, b = self.fixture(["wait 100"] * 5, max_seconds=2)
        self.assertEqual((await b.run("wait")).status, "timeout")

    async def test_finite_guard_stops_on_third_unchanged_click(self):
        _, b = self.fixture(["click 10 20"] * 4, changed=False, max_turns=6)
        result = await b.run("click")
        self.assertEqual(result.status, "stuck", result.error)
        self.assertEqual(b.executor.execute.await_count, 2)

    async def test_blocked_click_replans_without_posting_dependent_input(self):
        click = "click 10 20"
        lines = [click, click] + [click + '\ntype "unsafe"'] * 6 + ["click 30 40", 'done "ok"']
        _, b = self.fixture(lines, changed=False)
        result = await b.run("click")
        self.assertEqual((result.status, result.turns), ("done", 10), result.error)
        self.assertEqual(
            [a.args[0].raw for a in b.executor.execute.await_args_list], [click, click, "click 30 40", 'done "ok"']
        )
        self.assertIn("do not replay", b.provider.contexts[3].lower())
        self.assertEqual([a.args[0] for a in b._idle_backoff.await_args_list][:6], [0.5, 1, 2, 4, 8, 8])

    async def test_stop_after_many_blocked_turns(self):
        _, b = self.fixture(["click 10 20"] * 10, changed=False, mode="drive")

        async def stop_after_backoff(delay):
            if delay == 8:
                b.killswitch.trigger("user stop")

        b._idle_backoff.side_effect = stop_after_backoff
        result = await b.run("click")
        self.assertEqual((result.status, result.summary, result.turns), ("stopped", "user stop", 7))
        self.assertEqual(b.executor.execute.await_count, 2)

    async def test_partially_posted_gesture_is_not_replayed(self):
        lines = ['double 10 20\ntype "unsafe"', "click 10 20 left x2", "double 10 20", "click 30 40", 'done "ok"']
        _, b = self.fixture(lines)
        execute = b.executor.execute.side_effect

        async def interrupted(cmd, frame):
            if b.executor.execute.await_count == 1:
                asyncio.get_running_loop().call_soon(b.ring.push, Frame(b"", 500, 500, 1))
                return ExecResult(cmd, error="background_mouse_interrupted")
            return await execute(cmd, frame)

        b.executor.execute.side_effect = interrupted
        result = await b.run("click")
        self.assertEqual((result.status, result.turns), ("done", 5), result.error)
        self.assertIn("partially executed", b.provider.contexts[1])
        self.assertEqual(
            [a.args[0].raw for a in b.executor.execute.await_args_list], ["double 10 20", "click 30 40", 'done "ok"']
        )

    async def test_stop_while_waiting_for_frame_after_partial_gesture(self):
        _, b = self.fixture(["drag 10 20 30 40", "click 20 30"])

        async def interrupted(cmd, frame):
            asyncio.get_running_loop().call_soon(b.killswitch.trigger, "user stop")
            return ExecResult(cmd, error="background_mouse_interrupted")

        b.executor.execute.side_effect = interrupted
        async with asyncio.timeout(1):
            result = await b.run("draw")
        self.assertEqual((result.status, result.summary), ("stopped", "user stop"))
        self.assertEqual(b.executor.execute.await_count, 1)

    async def test_interrupt_recovery_not_used_for_drive_or_finite_tasks(self):
        for options in ({"mode": "drive"}, {"max_turns": 6}):
            _, b = self.fixture(["click 10 20"], **options)
            b.executor.execute.side_effect = lambda cmd, frame: ExecResult(cmd, error="background_mouse_interrupted")
            result = await b.run("click")
            prefix = "command failed or denied"
            reason = prefix if "max_turns" in options else prefix + ": input_failed:click"
            self.assertEqual((result.status, result.summary), ("stopped", reason))

    async def test_continuous_unposted_failures_wait_and_replan_without_hard_cap(self):
        errors = ["no_target_app", "open_not_found", "element_disabled", "no_frame_mapping", "stale_target"]
        lines = ["click 11 21", 'open "Fixture"', "click 12 22", "click 13 23", "click 14 24"]
        for mode in ("background", "drive"):
            batch = [line + '\ntype "unsafe"' for line in lines]
            _, b = self.fixture(batch + ["click 30 40", 'done "ok"'], mode=mode)
            execute = b.executor.execute.side_effect

            async def rejected(cmd, frame):
                n = b.executor.execute.await_count
                if n <= len(errors):
                    asyncio.get_running_loop().call_soon(b.ring.push, Frame(b"", 500, 500, n, changed=False))
                    return ExecResult(cmd, error=errors[n - 1])
                return await execute(cmd, frame)

            b.executor.execute.side_effect = rejected
            result = await b.run("act")
            self.assertEqual((result.status, result.turns), ("done", 7), result.error)
            self.assertEqual(
                [a.args[0].raw for a in b.executor.execute.await_args_list], lines + ["click 30 40", 'done "ok"']
            )
            self.assertEqual([a.args[0] for a in b._idle_backoff.await_args_list], [0.5, 1, 2])
            for n, error in enumerate(errors):
                self.assertIn(f"No input was posted ({error})", b.provider.contexts[n + 1])

    async def test_successful_url_open_discards_same_batch_only_in_continuous_mode(self):
        url = "https://example.org/live"
        command = f'open "{url}"'
        batch = command + f'\npress cmd+l\ntype "{url}"\npress return\ndone "early"'
        for mode in ("background", "drive"):
            _, b = self.fixture([batch, 'done "verified"'], mode=mode)
            execute = b.executor.execute.side_effect

            async def accepted(cmd, frame):
                result = await execute(cmd, frame)
                if cmd.verb == "open":
                    asyncio.get_running_loop().call_soon(b.ring.push, Frame(b"", 500, 500, 4))
                return result

            b.executor.execute.side_effect = accepted
            result = await b.run("open site")
            self.assertEqual((result.status, result.turns, result.summary), ("done", 2, "verified"))
            self.assertEqual([a.args[0].raw for a in b.executor.execute.await_args_list], [command, 'done "verified"'])
            self.assertIn("browser accepted", b.provider.contexts[-1])
            b._verify_done.assert_awaited_once_with("verified")
        for first, limits in [(command, {"max_turns": 2}), ('open "Safari"', {})]:
            _, b = self.fixture([first + '\nwait 100\ndone "ok"'], **limits)
            self.assertEqual((await b.run("open")).status, "done")
            self.assertEqual(b.executor.execute.await_count, 3)

    async def test_denied_url_stop_and_sanitized_reasons(self):
        for verdict, response, reason in (
            ("confirm", None, "confirmation_missing"), ("confirm", False, "confirmation_missing"),
            ("deny", None, "safety_block"),
        ):
            s, b = self.fixture(['open "https://example.com/private"\npress return'], mode="drive")
            b.gate.assess.return_value = Verdict(verdict, "private data")
            s.request = AsyncMock(return_value=response)
            result = await b.run("open site")
            self.assertEqual((result.status, result.summary), ("stopped", f"command failed or denied: {reason}:open"))
            b.executor.execute.assert_not_awaited()

    async def test_uncertain_post_and_boundary_errors_stop_without_retry(self):
        for error in (
            "no acknowledgement", "off_target_app", "off_target_element", "independent_input_refused",
            "target_changed", "replacement_unverified", "selection_unverified", "permission_denied",
            "no_target_app: extra data", "unknown private text",
        ):
            _, b = self.fixture(['type "private"\npress return'])
            b.executor.execute.side_effect = lambda cmd, frame: ExecResult(cmd, error=error)
            result = await b.run("type")
            reason = "no_ack" if error == "no acknowledgement" else "input_failed"
            self.assertEqual((result.status, result.summary), ("stopped", f"command failed or denied: {reason}:type"))
            self.assertEqual(b.executor.execute.await_count, 1)

    async def test_refused_confirmation_never_sent(self):
        s, b = self.fixture(["click 10 20"])
        b.gate.assess.return_value = Verdict("confirm", "check first")
        s.request = AsyncMock(return_value=False)
        result = await b.run("click")
        self.assertEqual(result.status, "stopped", result.error)
        self.assertEqual(result.summary, "command failed or denied: confirmation_missing:click")
        self.assertEqual(s.request.await_args.args[1:3], ("confirm.request", 60))
        b.executor.execute.assert_not_awaited()

    async def test_stop_cancels_backoff_and_outer_plan_has_no_deadline(self):
        s, b = self.fixture(["wait 100"] * 6)
        waiting = asyncio.Event()

        async def wait_until_cancelled(delay):
            waiting.set()
            await asyncio.Event().wait()

        b._idle_backoff.side_effect = wait_until_cancelled
        s.fresh = AsyncMock()
        task = s.tasks.add("wait", activate=True)
        s.current = task.id
        async with asyncio.timeout(2):
            with patch("freefall.server.session.asyncio.timeout", wraps=asyncio.timeout) as timeout:
                s.job = asyncio.create_task(s.plan(b, task))
                await waiting.wait()
                timeout.assert_any_call(None)
                await s.stop(notify=False)
        self.assertTrue(s.job.cancelled())
        self.assertIsNone(s.current)
        self.assertEqual(b.executor.execute.await_count, 3)


if __name__ == "__main__":
    unittest.main()
