import json
import unittest

from announce import APK, LINUX, REPO, announcements, github_releases, publish


def release(version, *files, body="", draft=False, prerelease=False):
    tag = f"v{version}"
    return {
        "tag_name": tag,
        "body": body,
        "draft": draft,
        "prerelease": prerelease,
        "assets": [
            {
                "name": file,
                "state": "uploaded",
                "digest": "sha256:" + "ab" * 32,
                "browser_download_url": f"https://github.com/{REPO}/releases/download/{tag}/{file}",
            }
            for file in files
        ],
    }


class AnnouncementsTest(unittest.TestCase):
    def test_selects_current_releases_across_platforms_and_numeric_versions(self):
        later_phones = [
            release(f"2.10.{patch}", APK["arm64"])
            for patch in range(24)
        ]
        catalog, notice = announcements([
            release("2.11.0", APK["universal"], prerelease=True),
            release("2.10.24", LINUX, draft=True),
            release("2.9.9", LINUX),
            release("2.9.7", LINUX),
            release("2.9.6", APK["universal"]),
            release("2.9.5", body="A fix\n<!-- priority: high -->"),
            *later_phones,
        ])

        self.assertEqual(notice, {
            "kind": "release", "arm64": "2.10.23", "armv7": "2.9.6", "universal": "2.9.6",
        })
        self.assertEqual(catalog[0]["tag_name"], "v2.10.23")
        self.assertEqual([row["tag_name"] for row in catalog[-3:]], [
            "v2.9.9", "v2.9.6", "v2.9.5",
        ])
        self.assertEqual(catalog[-3]["assets"][0]["digest"], "sha256:" + "ab" * 32)

    def test_ignores_unpublished_asset_and_official_url_mismatch(self):
        newest = release("2.0", APK["arm64"], LINUX)
        newest["assets"][0]["state"] = "starter"
        newest["assets"][1]["browser_download_url"] = "https://example.com/archive"
        catalog, notice = announcements([newest, release("1.0", APK["arm64"])])
        self.assertEqual(catalog[0]["assets"], [])
        self.assertEqual(notice, {"kind": "release", "arm64": "1.0"})

    def test_paginates_and_writes_catalog_before_sending_push(self):
        pages = []
        def read(url, token):
            pages.append(url)
            return [release(f"2.0.{i}", APK["arm64"]) for i in range(100)] if len(pages) == 1 else [
                release("1.0", LINUX)
            ]

        catalog, notice = announcements(github_releases("github-token", send=read))
        self.assertTrue(pages[-1].endswith("page=2"))
        self.assertEqual(catalog[-1]["tag_name"], "v1.0")

        calls = []
        def send(url, token, **options):
            calls.append((url, token, options))

        publish("https://test.firebaseio.com", "google-token", catalog, notice, send=send)
        self.assertEqual(calls[0][0], "https://test.firebaseio.com/updates/v1.json")
        self.assertEqual(calls[0][2]["method"], "PUT")
        self.assertEqual(json.loads(calls[0][2]["body"]), catalog)
        self.assertEqual(calls[1][2]["body"]["message"]["data"], notice)

    def test_failed_catalog_write_never_sends_push(self):
        def send(url, token, **options):
            self.assertEqual(options["method"], "PUT")
            raise OSError("database unavailable")

        with self.assertRaises(OSError):
            publish("https://test.firebaseio.com", "token", [], {"kind": "release", "arm64": "1.0"}, send=send)


if __name__ == "__main__":
    unittest.main()
