import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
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

        firebase = Firebase()
        publish(DATABASE, "google-token", catalog, notice, send=firebase.send)
        self.assertEqual(firebase.writes[0][0], CATALOG)
        self.assertEqual(json.loads(firebase.writes[0][1]), {"revision": 1, "releases": catalog})
        self.assertEqual(firebase.pushes[0]["message"]["data"], {**notice, "revision": "1"})

    def test_asset_only_upload_replaces_the_linux_offer_without_another_android_push(self):
        older = release("2.144.0", LINUX)
        before = release("2.145.0", APK["arm64"])
        after = release("2.145.0", APK["arm64"], LINUX)
        firebase = Firebase()
        for newest in (before, after, after):
            catalog, notice = announcements([older, newest])
            publish(DATABASE, "google-token", catalog, notice, send=firebase.send)

        catalogs = [json.loads(body) for url, body in firebase.writes if url == CATALOG]
        self.assertEqual([catalog["revision"] for catalog in catalogs], [1, 2])
        self.assertEqual([a["name"] for a in catalogs[0]["releases"][0]["assets"]], [APK["arm64"]])
        self.assertEqual([a["name"] for a in catalogs[1]["releases"][0]["assets"]], [APK["arm64"], LINUX])
        self.assertEqual(len(firebase.pushes), 1)

    def test_withdrawal_and_restoration_advance_the_same_publisher_revision(self):
        firebase = Firebase()
        version = release("2.148.0", APK["arm64"])
        for releases in ([version], [], [version]):
            catalog, notice = announcements(releases)
            publish(DATABASE, "google-token", catalog, notice, send=firebase.send)

        catalogs = [json.loads(body) for url, body in firebase.writes if url == CATALOG]
        self.assertEqual([catalog["revision"] for catalog in catalogs], [1, 2, 3])
        self.assertEqual(catalogs[1]["releases"], [])
        self.assertEqual([push["message"]["data"]["revision"] for push in firebase.pushes], ["1", "3"])

    def test_seeding_a_numbered_catalog_replaces_an_old_pilot_receipt(self):
        firebase = Firebase()
        catalog, notice = announcements([release("2.148.0", APK["arm64"])])
        firebase.items[CATALOG] = json.dumps(catalog)
        firebase.items[RECEIPT] = notice

        publish(DATABASE, "token", catalog, notice, send=firebase.send)

        self.assertEqual(json.loads(firebase.items[CATALOG]), {"revision": 1, "releases": catalog})
        self.assertEqual(firebase.pushes[0]["message"]["data"]["revision"], "1")
        self.assertEqual(firebase.items[RECEIPT], {"revision": 1, "notice": notice})

    def test_failed_catalog_write_never_sends_push(self):
        firebase = Firebase()
        firebase.fail = CATALOG
        with self.assertRaises(OSError):
            publish(DATABASE, "token", [], {"kind": "release", "arm64": "1.0"}, send=firebase.send)
        self.assertEqual(firebase.pushes, [])

    def test_a_failed_push_is_retried_without_rewriting_the_catalog(self):
        firebase = Firebase()
        firebase.fail = "push"
        catalog, notice = announcements([release("2.0", APK["arm64"])])
        with self.assertRaises(OSError):
            publish(DATABASE, "token", catalog, notice, send=firebase.send)
        self.assertEqual([url for url, _ in firebase.writes], [CATALOG])

        firebase.fail = None
        publish(DATABASE, "token", catalog, notice, send=firebase.send)
        self.assertEqual([url for url, _ in firebase.writes], [CATALOG, RECEIPT])
        self.assertEqual(firebase.pushes[0]["message"]["data"], {**notice, "revision": "1"})


DATABASE = "https://test.firebaseio.com"
CATALOG = DATABASE + "/updates/v1.json"
RECEIPT = DATABASE + "/updates/androidSentV1.json"


class Firebase:
    def __init__(self):
        self.items = {}
        self.writes = []
        self.pushes = []
        self.fail = None

    def send(self, url, token, *, method="GET", body=None):
        target = "push" if method == "POST" else url
        if self.fail == target and method != "GET":
            raise OSError("Firebase unavailable")
        if method == "POST":
            self.pushes.append(body)
        elif method == "PUT":
            self.items[url] = body
            self.writes.append((url, body))
        else:
            return self.items.get(url)


class UploadAssetTest(unittest.TestCase):
    def test_dispatches_after_successful_upload_only(self):
        script = Path(__file__).with_name("upload_asset.sh").resolve()
        with TemporaryDirectory() as temp:
            path = Path(temp)
            fake_gh = path / "gh"
            fake_gh.write_text(
                '#!/bin/sh\nprintf "%s\\n" "$*" >> "$CALLS"\n'
                'if [ "$1" = release ]; then exit "$UPLOAD_STATUS"; fi\n'
            )
            fake_gh.chmod(0o755)
            for status in ("0", "7"):
                calls = path / f"calls-{status}"
                result = subprocess.run(
                    [str(script), "v2.145.0", "Caldo-linux-x64.tar.gz"],
                    env={
                        **os.environ,
                        "PATH": f"{path}:{os.environ['PATH']}",
                        "CALLS": str(calls),
                        "UPLOAD_STATUS": status,
                    },
                    capture_output=True,
                    check=False,
                )
                expected = [f"release upload --repo {REPO} v2.145.0 Caldo-linux-x64.tar.gz"]
                if status == "0":
                    expected.append(f"workflow run announce-release.yml --repo {REPO} --ref master")
                self.assertEqual(result.returncode, int(status))
                self.assertEqual(calls.read_text().splitlines(), expected)


if __name__ == "__main__":
    unittest.main()
