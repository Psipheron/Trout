import json, os, subprocess, sys, urllib.request, time, hashlib
repos = [
    ("mlx-community/Muse-Glimmer-1.5-30B-MLX-4bit", "Muse-Glimmer-1.5-30B-MLX-4bit"),
    ("exa-quants/Muse-Glimmer-1.5-30B-assistant-MLX-4bit", "Muse-Glimmer-1.5-30B-assistant-MLX-4bit"),
]
host = "https://huggingface.co"
base = os.path.expanduser("~/.omlx/models")
def sha256(path):
    h=hashlib.sha256()
    with open(path,'rb') as f:
        while True:
            b=f.read(8*1024*1024)
            if not b: break
            h.update(b)
    return h.hexdigest()
for repo, dirname in repos:
    dest = os.path.join(base, dirname)
    os.makedirs(dest, exist_ok=True)
    print("=== downloading", repo, "->", dest, flush=True)
    data = json.loads(urllib.request.urlopen(f"{host}/api/models/{repo}?blobs=true", timeout=30).read())
    for item in data["siblings"]:
        fname = item["rfilename"]
        out_path = os.path.join(dest, fname)
        os.makedirs(os.path.dirname(out_path), exist_ok=True)
        expected = item.get("size")
        lfs = item.get("lfs") or {}
        sha = lfs.get("sha256") or ""
        url = f"{host}/{repo}/resolve/main/{fname}"
        if expected and os.path.exists(out_path) and os.path.getsize(out_path) == expected:
            if sha and os.path.getsize(out_path) > 100_000_000:
                print("VERIFY", fname, flush=True)
                if sha256(out_path) != sha:
                    print("HASH MISMATCH; removing", fname, flush=True)
                    os.remove(out_path)
                else:
                    ctrl = out_path + ".aria2"
                    if os.path.exists(ctrl): os.remove(ctrl)
                    print("OK", fname, flush=True)
                    continue
            else:
                ctrl = out_path + ".aria2"
                if os.path.exists(ctrl): os.remove(ctrl)
                print("OK", fname, flush=True)
                continue
        print("FILE", fname, flush=True)
        ok=False
        for attempt in range(3):
            r = subprocess.run([
                "aria2c", "-x", "16", "-s", "16", "-k", "1M", "-c",
                "--max-tries=5", "--retry-wait=2", "--timeout=30",
                "--summary-interval=30", "--console-log-level=warn", "--download-result=hide",
                "-d", os.path.dirname(out_path), "-o", os.path.basename(out_path), url
            ])
            if r.returncode == 0:
                ok=True; break
            print("retry", fname, "rc", r.returncode, flush=True)
            time.sleep(2)
        if not ok:
            print("FAILED", fname, flush=True)
            sys.exit(1)
        if expected and os.path.exists(out_path) and os.path.getsize(out_path) != expected:
            print("SIZE MISMATCH after download", fname, flush=True); sys.exit(1)
    print("=== done", repo, flush=True)
print("ALL DONE", flush=True)
