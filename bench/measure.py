#!/usr/bin/env python3
"""Measure generation speed of a running llama-server (OpenAI API).

Sends the same chat request N times and prints llama-server's own timings
(prompt tok/s, generation tok/s) plus wall-clock tok/s seen by the client.

  bench/measure.py --url http://127.0.0.1:8080 --runs 3 --tokens 256 --label "mac+ipad wifi"
"""
import argparse, json, statistics, time, urllib.request

import pathlib

EXPLAIN = ("Explain, step by step, how a CPU cache works, including cache lines, "
           "associativity, and what happens on a miss. Be thorough.")


def prompt_text(kind):
    """explain: free text. edit: rewrite a file, so the output mostly repeats
    the input, which is the case n-gram speculation is built for."""
    if kind == "edit":
        src = (pathlib.Path(__file__).parent / "edit_sample.py").read_text()
        return ("Rename the function `measure_once` to `run_single` everywhere in this file "
                "and return the complete updated file, nothing else.\n\n```python\n" + src + "```")
    return EXPLAIN

PROMPT_KIND = "explain"

def once(url, tokens, extra):
    body = {"messages": [{"role": "user", "content": prompt_text(PROMPT_KIND) + " /no_think"}],
            "max_tokens": tokens, "temperature": 0, "seed": 1,
            "cache_prompt": False, **extra}
    req = urllib.request.Request(url + "/v1/chat/completions", json.dumps(body).encode(),
                                 {"Content-Type": "application/json"})
    t0 = time.time()
    with urllib.request.urlopen(req, timeout=900) as r:
        res = json.load(r)
    wall = time.time() - t0
    t = res.get("timings", {})
    n = t.get("predicted_n") or res["usage"]["completion_tokens"]
    return {"gen_tps": t.get("predicted_per_second", 0.0),
            "pp_tps": t.get("prompt_per_second", 0.0),
            "n": n, "wall_tps": n / wall,
            "draft_n": t.get("draft_n"), "draft_accepted": t.get("draft_n_accepted")}

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", default="http://127.0.0.1:8080")
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--tokens", type=int, default=256)
    ap.add_argument("--label", default="")
    ap.add_argument("--prompt", choices=["explain", "edit"], default="explain",
                    help="explain: free text; edit: rewrite a file (n-gram friendly)")
    ap.add_argument("--json-out", help="append the result as one JSON line here")
    a = ap.parse_args()
    global PROMPT_KIND
    PROMPT_KIND = a.prompt
    once(a.url, 16, {})  # warm-up: loads weights to the GPUs, fills caches
    runs = [once(a.url, a.tokens, {}) for _ in range(a.runs)]
    for i, r in enumerate(runs, 1):
        extra = f"  draft {r['draft_accepted']}/{r['draft_n']}" if r.get("draft_n") else ""
        print(f"  run {i}: gen {r['gen_tps']:.2f} tok/s  prompt {r['pp_tps']:.1f} tok/s  "
              f"({r['n']} tokens, client {r['wall_tps']:.2f} tok/s){extra}")
    med = statistics.median(r["gen_tps"] for r in runs)
    pp = statistics.median(r["pp_tps"] for r in runs)
    print(f"{a.label or a.url}: generation {med:.2f} tok/s (median of {a.runs}), prompt {pp:.1f} tok/s")
    if a.json_out:
        with open(a.json_out, "a") as f:
            f.write(json.dumps({"label": a.label, "prompt": a.prompt, "gen_tps": med, "pp_tps": pp, "runs": runs}) + "\n")

if __name__ == "__main__":
    main()
