"""Tiny HTTP latency probe used as an edit-benchmark sample."""
import socket
import statistics
import time


def measure_once(host, port, timeout=2.0):
    """Open a TCP connection and return the connect time in milliseconds."""
    start = time.perf_counter()
    with socket.create_connection((host, port), timeout=timeout):
        pass
    return (time.perf_counter() - start) * 1000.0


def measure_many(host, port, count=20, delay=0.05):
    """Call measure_once `count` times and collect the samples."""
    samples = []
    for _ in range(count):
        try:
            samples.append(measure_once(host, port))
        except OSError as exc:
            print(f"probe failed: {exc}")
        time.sleep(delay)
    return samples


def summarize(samples):
    """Return min / median / p95 / max of the samples."""
    if not samples:
        return None
    ordered = sorted(samples)
    p95 = ordered[min(len(ordered) - 1, int(len(ordered) * 0.95))]
    return {
        "min": ordered[0],
        "median": statistics.median(ordered),
        "p95": p95,
        "max": ordered[-1],
    }


def report(host, port, count=20):
    """Probe a host and print a one-line summary."""
    samples = measure_many(host, port, count=count)
    stats = summarize(samples)
    if stats is None:
        print(f"{host}:{port} unreachable")
        return
    print(
        f"{host}:{port} min {stats['min']:.2f} ms, median {stats['median']:.2f} ms, "
        f"p95 {stats['p95']:.2f} ms, max {stats['max']:.2f} ms"
    )


if __name__ == "__main__":
    import sys

    target = sys.argv[1] if len(sys.argv) > 1 else "127.0.0.1"
    report(target, int(sys.argv[2]) if len(sys.argv) > 2 else 50052)
    first = measure_once(target, 50052)
    print(f"first probe {first:.2f} ms")
