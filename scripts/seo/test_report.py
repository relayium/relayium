import io
import unittest
import report


class ReportTest(unittest.TestCase):
    def test_rates_and_missing(self):
        rows = report.aggregate(io.StringIO(
            "period,impressions,clicks,signup,search_visits\n"
            "2026-01-01,40,5,2,10\n2026-02-01,0,0,,0\n"))
        output = report.render(rows)
        self.assertIn("12.50%", output)
        self.assertIn("20.00%", output)
        self.assertIn(">—<", output)
        self.assertNotIn("<script", output)
        self.assertLess(output.index("2026-02-01"), output.index("2026-01-01"))

    def test_raw_inputs_refused(self):
        for csv in ("period,url\n2026-01-01,/d/example",
                    "period,ai_citations\n2026-02-01,-4",
                    "period,clicks\n2026-02-01,1\n2026-02-01,2",
                    "period,clicks\n<script>,1"):
            with self.assertRaises(ValueError):
                report.aggregate(io.StringIO(csv))

    def test_google_query_privacy(self):
        rows = [{"keys":[name],"impressions":imp,"position":rank,"clicks":2}
                for name,imp,rank in [("Relayium Mac",9,1),("test one",5,10),("test two",15,2)]]
        metrics = report.summarize([{"impressions":45,"clicks":9}], rows)
        self.assertEqual(metrics, {"impressions":45,"clicks":9,
                                  "visible_impressions":29,"generic_impressions":20,"generic_clicks":4,"position":4.0})
        self.assertNotIn("test one",report.render({"2026-02-01":metrics}))

    def test_brand_variants_and_coverage(self):
        terms = ["Relayium.com", "Relay-Ium CLI", "Ｒｅｌａｙｉｕｍ", "relay.ium", "relay_ium", "relay transfer"]
        rows = [{"keys":[term], "impressions":2, "position":1, "clicks":1} for term in terms]
        metrics = report.summarize([{"impressions":50, "clicks":10}], rows)
        self.assertEqual(metrics["visible_impressions"], 12)
        self.assertEqual(metrics["generic_impressions"], 2)
        self.assertEqual(metrics["generic_clicks"], 1)
        view = report.render({"2026-02-01":metrics})
        self.assertIn("24.00%", view)
        self.assertNotIn(terms[-1], view)
        self.assertNotIn("generic_clicks",report.summarize([], []))
        self.assertEqual(report.summarize([], rows[:1])["generic_clicks"], 0)

    def test_csv_coverage_and_duplicates(self):
        rows = report.aggregate(io.StringIO("period,visible_impressions,impressions\n2026-01-01,3,8\n"))
        self.assertIn("37.50%",report.render(rows))
        with self.assertRaises(ValueError):
            report.aggregate(io.StringIO("period,clicks,clicks\n2026-01-01,1,5\n"))

if __name__ == "__main__":
    unittest.main()
