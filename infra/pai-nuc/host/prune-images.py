#!/usr/bin/env python3
"""Delete old agent-platform images from pai. Run through bin/prune-images.sh.

These images are imported by hand and are in no registry, so a deleted one has to
be rebuilt. Kept: anything a container or Kubernetes object refers to (old
ReplicaSets included, which is what a rollback uses), and the newest KEEP builds
of each image. Also deleted: images with no name at all whose build steps show
they are platform builds, left behind when their tag was reused. Everything else
on pai is left alone.
"""
import json
import re
import subprocess
import sys
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor

KEEP = 5
PREFIX = "docker.io/library/agent-platform-"
# Files and programs that only agent-platform's Dockerfiles copy or start.
PLATFORM_BUILD = re.compile(
    r"\b(agentplatform|storybook-static|(runner|broker|facade|connector|executor|codex_proxy|renderer)\.py|ttrpg-host"
    r"|apps/(news|running|stockmarket|judgment|tcms)/)")
KINDS = "deploy,sts,ds,cronjob,job,pod,rs"


def k3s(*args):
    return subprocess.run(["k3s", *args], check=True, capture_output=True, text=True).stdout


def strings(value):
    if isinstance(value, dict):
        value = list(value.values())
    if isinstance(value, list):
        for item in value:
            yield from strings(item)
    elif isinstance(value, str):
        yield value


def spec(image_id):
    return json.loads(k3s("crictl", "inspecti", image_id))["info"]["imageSpec"]


def created(image_id):
    return spec(image_id)["created"]


def is_platform_build(image_id):
    found = spec(image_id)
    steps = [step.get("created_by", "") for step in found.get("history", [])]
    return bool(PLATFORM_BUILD.search(json.dumps([steps, found["config"].get("Entrypoint"), found["config"].get("Cmd")])))


def main():
    delete = "--delete" in sys.argv[1:]
    images = json.loads(k3s("crictl", "images", "-o", "json"))["images"]
    containers = json.loads(k3s("crictl", "ps", "-a", "-o", "json"))["containers"]
    objects = json.loads(k3s("kubectl", "get", KINDS, "-A", "-o", "json"))["items"]
    if not containers or not objects:
        sys.exit("Found no containers or no Kubernetes objects, so can't tell what is in use.")

    # Any string counts, because the runner images are named in environment values.
    named = {s.removeprefix("docker.io/library/") for s in strings(objects)}
    used_ids = {c.get("imageId") for c in containers} | {c["image"]["image"] for c in containers}

    def in_use(image):
        return image["id"] in used_ids or image["id"] in named or any(
            tag.removeprefix("docker.io/library/") in named for tag in image["repoTags"])

    builds, unnamed = defaultdict(list), []
    for image in images:
        tags = image["repoTags"]
        if not tags and not image["repoDigests"]:
            unnamed.append(image)
        elif tags and all(tag.startswith(PREFIX) for tag in tags):
            builds[tags[0].rsplit(":", 1)[0]].append(image)

    with ThreadPoolExecutor(8) as pool:
        ours = pool.map(is_platform_build, (i["id"] for i in unnamed))
        old = [i for i, platform in zip(unnamed, ours) if platform and not in_use(i)]
        print(f"unnamed: delete {len(old)} of {len(unnamed)}")
        for repo, found in sorted(builds.items()):
            dates = dict(zip((i["id"] for i in found), pool.map(created, (i["id"] for i in found))))
            found.sort(key=lambda i: dates[i["id"]], reverse=True)
            drop = [i for n, i in enumerate(found) if n >= KEEP and not in_use(i)]
            kept = [i["repoTags"][0].rsplit(":", 1)[1] for i in found if i not in drop]
            print(f"{repo.removeprefix(PREFIX)}: delete {len(drop)} of {len(found)}, keep {' '.join(kept)}")
            old += drop

    if not delete:
        print(f"Would delete {len(old)} images. Nothing was deleted: pass --delete to do it.")
        return
    failed = 0
    for image in old:
        result = subprocess.run(["k3s", "crictl", "rmi", image["id"]], capture_output=True, text=True)
        if result.returncode:
            failed += 1
            print("could not delete", image["id"][:19], result.stderr.strip()[-200:])
    print(f"Deleted {len(old) - failed} images, {failed} failed.")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
