import importlib.util
import io
from unittest.mock import patch
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
spec = importlib.util.spec_from_file_location('terminal', Path(__file__).resolve().parents[1] / 'terminal-perf.py')
t = importlib.util.module_from_spec(spec)
spec.loader.exec_module(t)


class TerminalMetricsTests(unittest.TestCase):
    def test_redraw_of_previous_phase_is_not_new_phase_arrival_latency(self):
        with tempfile.TemporaryDirectory() as directory:
            metrics, phases = Path(directory) / 'metrics.jsonl', Path(directory) / 'phases.jsonl'
            metrics.write_text('\n'.join(map(json.dumps, [
                dict(e='start', wall_ms=0),
                dict(e='recv', boot='b', proj=1, rev=1, t=0, decode=1, bytes=1, patch=False, cols=10, rows=5),
                dict(e='draw', boot='b', proj=1, rev=1, t=2_000_000, dur=10),
            ])))
            phases.write_text(json.dumps(dict(name='mouse-click', start_ms=1, end_ms=3)))
            result = t.e2e_summary(metrics, phases)[0]
            self.assertEqual(result['frames'], 0)
            self.assertEqual(result['fps_drawn'], 0)
            self.assertIsNone(result['e2e_p50_ms'])
            self.assertEqual(result['draws'], 1)  # local redraw still costs CPU

    def test_sustained_player_repeats_fixture_until_the_requested_duration(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'short.txt'
            path.write_text('a\n')
            clock = [0.0]
            def sleep(seconds):
                clock[0] += seconds
            output = io.StringIO()
            with patch('time.monotonic', side_effect=lambda: clock[0]), patch('time.sleep', side_effect=sleep), patch('sys.stdout', output):
                t.play(path, 10, None, 0.25)
            self.assertEqual(output.getvalue(), 'a\na\na\n\x1b[0m\n')

    def test_empty_stage_and_workspace_runs_are_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'empty.jsonl'
            path.write_text('{}\n')
            for report in [t.bench_report, t.core_bench_report, t.files_report]:
                with self.subTest(report=report.__name__), self.assertRaisesRegex(ValueError, 'empty'):
                    report(path, None)

    def test_core_bench_report_formats_emulate_stage(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'core.jsonl'
            path.write_text('\n'.join(map(json.dumps, [
                dict(config=dict(cols=200, rows=60, frames=240, font='FiraCode')),
                dict(scenario='ascii-scroll', stage='emulate', p50_us=120.5, p95_us=180.0),
                dict(scenario='ascii-scroll', stage='layout', p50_us=300.0, p95_us=420.0),
                dict(scenario='ascii-scroll', stage='layout-cold', p50_us=900.0, p95_us=1100.0),
                dict(scenario='ascii-scroll', stage='layout-seen', p50_us=150.0, p95_us=200.0),
                dict(scenario='ascii-scroll', stage='draw', p50_us=250.0, p95_us=310.0),
                dict(scenario='ascii-scroll', stage='burst', p50_us=800.0, p95_us=950.0, fps=1150.0),
            ])))
            output = io.StringIO()
            with patch('sys.stdout', output):
                t.core_bench_report(path, None)
            text = output.getvalue()
            self.assertIn('emulate p50 µs', text)
            self.assertIn('ascii-scroll', text)
            self.assertIn('120.5', text)
            self.assertIn('1150', text)

    def test_spaces_switch_tracks_blank_first_content_settled_and_spans(self):
        with tempfile.TemporaryDirectory() as directory:
            metrics, phases = Path(directory) / 'metrics.jsonl', Path(directory) / 'phases.jsonl'
            metrics.write_text('\n'.join(map(json.dumps, [
                dict(e='start', wall_ms=0),
                dict(e='mouse', kind='spaces', t_event=1_000_000, t=1_200_000),
                dict(e='recv', boot='b2', proj=0, rev=1, t=5_000_000, decode=100_000, bytes=0, patch=False, cols=100, rows=40),
                dict(e='draw', boot='b2', proj=0, rev=1, t=6_000_000, dur=200_000),
                dict(e='recv', boot='b2', proj=0, rev=2, t=20_000_000, decode=300_000, bytes=4096, patch=True, cols=100, rows=40),
                dict(e='draw', boot='b2', proj=0, rev=2, t=22_000_000, dur=500_000),
                dict(e='recv', boot='b2', proj=0, rev=3, t=25_000_000, decode=200_000, bytes=1024, patch=True, cols=100, rows=40),
                dict(e='draw', boot='b2', proj=0, rev=3, t=27_000_000, dur=300_000),
                dict(e='span', name='core-read-tree', t=1_500_000, dur=12_000_000),
                dict(e='span', name='core-attach', t=14_000_000, dur=4_000_000),
            ])))
            phases.write_text(json.dumps(dict(name='spaces', start_ms=0, end_ms=50)))
            result = t.e2e_summary(metrics, phases)[0]
            mouse = result['mouse']
            self.assertEqual(mouse['kind'], 'spaces')
            self.assertEqual(mouse['matched'], 1)
            self.assertEqual(mouse['blank_first'], 1)
            self.assertAlmostEqual(mouse['drawn_p50_ms'], 5.0)
            self.assertAlmostEqual(mouse['content_drawn_p50_ms'], 21.0)
            self.assertAlmostEqual(mouse['settled_drawn_p50_ms'], 26.0)
            self.assertEqual(result['spans']['core-read-tree']['count'], 1)
            self.assertAlmostEqual(result['spans']['core-read-tree']['p50_ms'], 12.0)
            self.assertAlmostEqual(result['spans']['core-attach']['p50_ms'], 4.0)

    def test_spaces_switch_matches_coalesced_first_frame(self):
        with tempfile.TemporaryDirectory() as directory:
            metrics, phases = Path(directory) / 'metrics.jsonl', Path(directory) / 'phases.jsonl'
            metrics.write_text('\n'.join(map(json.dumps, [
                dict(e='start', wall_ms=0),
                dict(e='mouse', kind='spaces', t_event=1_000_000, t=1_100_000),
                dict(e='recv', boot='b2', proj=0, rev=1, t=5_000_000, decode=100_000, bytes=0, patch=False, cols=100, rows=40),
                dict(e='recv', boot='b2', proj=0, rev=2, t=8_000_000, decode=200_000, bytes=16384, patch=True, cols=100, rows=40),
                dict(e='draw', boot='b2', proj=0, rev=2, t=10_000_000, dur=300_000),
            ])))
            phases.write_text(json.dumps(dict(name='spaces', start_ms=0, end_ms=50)))
            result = t.e2e_summary(metrics, phases)[0]
            mouse = result['mouse']
            self.assertEqual(mouse['matched'], 1)
            self.assertEqual(mouse['blank_first'], 0)
            self.assertAlmostEqual(mouse['drawn_p50_ms'], 9.0)
            self.assertAlmostEqual(mouse['content_drawn_p50_ms'], 9.0)


class CorePhaseZeroTests(unittest.TestCase):
    class Screen:
        def at(self, timestamp):
            return timestamp + 16_000_000

    def switches(self, missing=False, flash=False):
        events = []
        for index in range(20):
            start = index * 1_000_000_000
            events.append(dict(e='gesture-start', id=str(index), kind='tabs', t=start, outgoing_boot='old'))
            if flash:
                events.extend([
                    dict(e='paint', t=start + 1, boot='old', visible='true', provisional='true', sentinel='false'),
                    dict(e='paint', t=start + 2, boot='', visible='false', provisional='false', sentinel='false'),
                ])
            events.extend([
                dict(e='paint', t=start + 10_000_000, boot='new', visible='true', provisional='false', sentinel='false'),
                dict(e='paint', t=start + 20_000_000, boot='new', visible='true', provisional='false', sentinel='false' if missing else 'true'),
                dict(e='gesture-end', id=str(index), kind='tabs', t=start + 100_000_000),
            ])
        return events

    def test_twenty_complete_pairs_use_sentinel_and_content_screen(self):
        result = t.core_switches(self.switches(), 'tabs', self.Screen())
        self.assertTrue(result['valid'])
        self.assertEqual(result['matched'], 20)
        self.assertEqual(result['settled_p50_ms'], 20)
        self.assertEqual(result['screen_p50_ms'], 26)

    def test_provisional_then_show_nil_then_sentinel_is_a_flash(self):
        result = t.core_switches(self.switches(flash=True), 'tabs', self.Screen())
        self.assertFalse(result['valid'])
        self.assertEqual(result['blank_first'], 0)
        self.assertEqual(result['transition_blank_flashes'], 20)
        self.assertEqual(result['provisional'], 20)

    def test_nonzero_pty_bytes_do_not_make_a_blank_surface_visible(self):
        events = self.switches()
        events.insert(1, dict(e='paint', t=1, boot='new', visible='false', provisional='false', sentinel='false'))
        events.insert(1, dict(e='recv', t=1, bytes=20000))
        result = t.core_switches(events, 'tabs', self.Screen())
        self.assertEqual(result['blank_first'], 1)
        self.assertFalse(result['valid'])

    def test_missing_sentinel_never_falls_back_to_last_draw(self):
        result = t.core_switches(self.switches(missing=True), 'tabs', self.Screen())
        self.assertEqual(result['settled'], 0)
        self.assertEqual(result['matched'], 0)
        self.assertFalse(result['valid'])

    def test_outgoing_content_is_not_the_first_current_frame(self):
        events = self.switches()
        events.insert(1, dict(e='paint', t=1, boot='old', visible='true', provisional='false', sentinel='false'))
        result = t.core_switches(events, 'tabs', self.Screen())
        self.assertEqual(result['content_drawn_p50_ms'], 10)

    def test_missing_end_or_duplicate_id_rejects_series(self):
        events = self.switches()
        events.pop()
        self.assertFalse(t.core_switches(events, 'tabs', self.Screen())['valid'])
        events = self.switches()
        events[4]['id'] = '0'
        self.assertFalse(t.core_switches(events, 'tabs', self.Screen())['valid'])

    def test_coalesced_keys_match_progress_and_separate_promotion(self):
        events = []
        for index in range(100):
            fields = dict(id=str(index), run='r', expected='a' * (index + 1), t=index * 1000,
                          promotion='true' if index == 0 else 'false')
            events.extend([dict(e='key-start', **fields), dict(e='key', t=fields['t']), dict(e='key-end', **fields)])
        events.append(dict(e='core-promotion', t=1))
        events.append(dict(e='paint', t=200_000, text='a' * 100))
        events.append(dict(e='key-run-end', t=300_000, run='r'))
        result = t.core_keys(events, self.Screen())
        self.assertTrue(result['valid'])
        self.assertEqual(result['matched'], 100)
        self.assertEqual(len(result['promotion_ms']), 1)

    def test_valid_baseline_keeps_explicit_mode_metadata(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            events = self.switches() + [dict(e='span', name='core-attach', t=1, detail='result=ok,observe=true')] + [dict(e='pty-received', generation='g', bytes='12'),
                                       dict(e='pty-drained', generation='g', bytes='12')]
            (path / 'metrics.jsonl').write_text('\n'.join(map(json.dumps, events)))
            (path / 'phases.jsonl').write_text(json.dumps(dict(name='tabs')))
            metadata = dict(schema_version=2, mode='observer')
            for field in ('protocol', 'machine', 'os', 'arch', 'cpus', 'toolchain', 'package_revisions',
                          'fixture_sha256', 'window', 'workloads', 'load_processes', 'keys_under_load_workers',
                          'hc_version', 'stream_seconds', 'render_config', 'commit', 'checkout_sha256'):
                metadata[field] = 1
            (path / 'metadata.json').write_text(json.dumps(metadata))
            baseline = path / 'baseline.json'
            with patch.object(t, 'Screen', return_value=self.Screen()), patch('sys.stdout', io.StringIO()):
                t.validate_core(path / 'metrics.jsonl', path / 'phases.jsonl', baseline)
            record = json.loads(baseline.read_text())
            self.assertEqual(record['metadata']['mode'], 'observer')
            self.assertEqual(record['measurements']['tabs']['matched'], 20)

    def test_pty_mismatch_rejects_baseline(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            (path / 'metrics.jsonl').write_text('\n'.join(map(json.dumps, [
                dict(e='pty-received', bytes='12'), dict(e='pty-drained', bytes='11')])))
            (path / 'phases.jsonl').write_text('')
            with patch('sys.stdout', io.StringIO()), self.assertRaisesRegex(ValueError, 'baseline rejected'):
                t.validate_core(path / 'metrics.jsonl', path / 'phases.jsonl')


    def test_tui_tabs_summary_ignores_non_core_gestures(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            events = [dict(e='start', wall_ms=1000, pid=1),
                      dict(e='gesture-start', id='tabs-0', kind='tabs', backend='tui', t=1_000_000),
                      dict(e='mouse', kind='tabs', t_event=1_000_000, t=1_000_000),
                      dict(e='recv', boot='b', proj=1, rev=1, cols=80, rows=24, patch=False, bytes=10, t=2_000_000, decode=1000, gfx=0),
                      dict(e='draw', boot='b', proj=1, rev=1, t=3_000_000, dur=1000),
                      dict(e='gesture-end', id='tabs-0', kind='tabs', t=4_000_000)]
            (path / 'metrics.jsonl').write_text('\n'.join(map(json.dumps, events)))
            (path / 'phases.jsonl').write_text(json.dumps(dict(name='tabs', start_ms=1000, end_ms=1010)))
            summary = t.e2e_summary(path / 'metrics.jsonl', path / 'phases.jsonl')
            self.assertEqual(summary[0]['mouse']['matched'], 1)


if __name__ == '__main__':
    unittest.main()
