"""Publish the compatible Caldo builds from GitHub to Firebase."""

import json
import os
import re
from urllib.parse import quote, urlparse
from urllib.request import Request, urlopen

REPO = "EgorPanteleev/Caldo"
PROJECT = "caldo-87b60"
TOPIC = "caldo-releases-v1"
APK = {
    "arm64": "Caldo-arm64.apk",
    "armv7": "Caldo-armv7.apk",
    "universal": "Caldo-universal.apk",
}
LINUX = "Caldo-linux-x64.tar.gz"
NAMES = {*APK.values(), LINUX}
VERSION = re.compile(r"[0-9]{1,9}(?:\.[0-9]{1,9})*(?:\+[0-9]+)?")
URGENT = re.compile(r"<!--\s*priority:\s*high\s*-->", re.IGNORECASE)


def version_parts(tag):
    parts = [int(part) for part in tag.removeprefix("v").split("+")[0].split(".")]
    while len(parts) > 1 and parts[-1] == 0:
        parts.pop()
    return tuple(parts)


def announcements(releases):
    stable = []
    for release in releases:
        tag = release["tag_name"]
        if release["draft"] or release["prerelease"] or not VERSION.fullmatch(tag.removeprefix("v")):
            continue
        assets = []
        for asset in release["assets"]:
            name = asset["name"]
            if name not in NAMES or asset["state"] != "uploaded":
                continue
            path = f"https://github.com/{REPO}/releases/download"
            url = f"{path}/{quote(tag, safe='')}/{name}"
            if asset["browser_download_url"] not in (url, f"{path}/{tag}/{name}"):
                continue
            assets.append({
                "name": name,
                "browser_download_url": url,
                "digest": asset.get("digest"),
            })
        note = release.get("body") or ""
        stable.append({"tag_name": tag, "body": note, "assets": assets})

    stable.sort(key=lambda release: version_parts(release["tag_name"]), reverse=True)
    latest = {}
    catalog = []
    for index, release in enumerate(stable):
        names = {asset["name"] for asset in release["assets"]}
        missing = names - latest.keys()
        if index < 20 or missing or URGENT.search(release["body"]):
            catalog.append(release)
        for name in missing:
            latest[name] = release["tag_name"].removeprefix("v")

    notice = {"kind": "release"}
    for kind, name in APK.items():
        candidates = [latest[file] for file in {name, APK["universal"]} if file in latest]
        if candidates:
            notice[kind] = max(candidates, key=version_parts)
    return catalog, notice


def request(url, token, *, method="GET", body=None):
    headers = {
        "Authorization": f"Bearer {token}",
        "Accept": "application/json",
        "User-Agent": "Caldo release workflow",
    }
    data = None
    if body is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(body).encode()
    with urlopen(Request(url, data=data, headers=headers, method=method), timeout=30) as response:
        return json.load(response)


def github_releases(token, send=request):
    page = 1
    while True:
        releases = send(
            f"https://api.github.com/repos/{REPO}/releases?per_page=100&page={page}",
            token,
        )
        if not isinstance(releases, list):
            raise ValueError("Invalid GitHub releases response")
        yield from releases
        if len(releases) < 100:
            return
        page += 1


def publish(database, google_token, catalog, notice, send=request):
    address = urlparse(database)
    if (
        address.scheme != "https"
        or not address.hostname
        or not address.hostname.endswith((".firebaseio.com", ".firebasedatabase.app"))
        or address.username is not None
        or address.netloc != address.hostname
        or address.path not in ("", "/")
        or address.query
        or address.fragment
    ):
        raise ValueError("Expected the HTTPS root URL of Caldo's Firebase database")

    updates = f"{database.rstrip('/')}/updates"
    endpoint = f"{updates}/v1.json"
    # Write a numbered catalog before sending its push so Android can order
    # the two delivery paths, including when a release has been withdrawn.
    stored = send(endpoint, google_token)
    publication = json.loads(stored) if stored is not None else None
    if not isinstance(publication, dict):
        publication = {"revision": 0}
    revision = publication["revision"]
    if publication.get("releases") != catalog:
        revision += 1
        publication = {"revision": revision, "releases": catalog}
        # A string preserves empty arrays and replaces the whole catalog at once.
        send(
            endpoint, google_token, method="PUT",
            body=json.dumps(publication, separators=(",", ":"), ensure_ascii=False),
        )

    # Record the push separately so a successful catalog write followed by
    # a failed FCM send is retried on the next reconciliation.
    receipt = f"{updates}/androidSentV1.json"
    sent = send(receipt, google_token)
    if isinstance(sent, dict) and sent.get("notice") == notice:
        return
    if len(notice) > 1:
        send(
            f"https://fcm.googleapis.com/v1/projects/{PROJECT}/messages:send",
            google_token,
            method="POST",
            body={"message": {
                "topic": TOPIC,
                "data": {**notice, "revision": str(revision)},
                "android": {
                    "priority": "HIGH",
                    "collapse_key": TOPIC,
                    "ttl": "86400s",
                },
            }},
        )
    send(receipt, google_token, method="PUT", body={"revision": revision, "notice": notice})


def main():
    catalog, notice = announcements(github_releases(os.environ["GH_TOKEN"]))
    publish(os.environ["CALDO_RELEASE_DATABASE"], os.environ["GOOGLE_ACCESS_TOKEN"], catalog, notice)
    print(f"Published {len(catalog)} release records.")


if __name__ == "__main__":
    main()
