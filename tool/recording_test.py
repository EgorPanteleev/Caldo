import unittest

from recording import slowest_stage


class RecordingTest(unittest.TestCase):
    def test_scheduling_delays_surface_alongside_expensive_draws(self):
        drawing = dict(build=0.6, raster=27.3)
        opening = dict(build=4.4, raster=13.3, vsyncOverhead=189.5, rasterWait=0.1)
        queued = dict(build=1.2, raster=2.3, rasterWait=18.7)
        self.assertEqual(slowest_stage(queued), 18.7)
        self.assertEqual(slowest_stage(drawing), 27.3)
        self.assertEqual(max([drawing, opening, queued], key=slowest_stage), opening)


if __name__ == "__main__":
    unittest.main()
