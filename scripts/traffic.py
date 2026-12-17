#!/usr/bin/env python3
"""Simulated user traffic on the public API of the logistics application.

Mix of reads and writes that looks like real use, at a moderate and adjustable rate:
  - reads: public tracking of a parcel (known test parcels and parcels created by this
    run), a few unknown tracking numbers (404, a typing mistake), and now and then the
    administration list (only with an admin token);
  - writes: parcel creation, then tracking events that follow the parcel life cycle
    (created -> in_transit -> out_for_delivery -> delivered, a few returned).

It feeds the API request metrics (SLO2 dashboards), the database and its WAL archive,
without loading the small nodes: requests arrive at random (Poisson) around the target
rate, a few workers send them over kept-alive connections, and a request is skipped
rather than queued when every worker is busy.

The tokens are read from the environment, never from the command line:
  API_WRITE_TOKEN  writes (without it, the traffic is read-only)
  API_ADMIN_TOKEN  administration list (optional)

Stops at the end of --duration, on Ctrl+C or SIGTERM (requests in flight complete, then
a summary is printed), or by itself when most recent requests fail (safety stop).
Python standard library only.

Usage: traffic.py --base-url https://preprod.example.org [--rate 2] [--duration 10m]
"""
import argparse
import http.client
import json
import os
import random
import signal
import socket
import ssl
import sys
import threading
import time
from collections import Counter, defaultdict, deque
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from urllib.parse import urlsplit

USER_AGENT = "vae-traffic-simulator/1.0"
REQUEST_TIMEOUT = 10  # seconds
SLO2_P95_SECONDS = 0.5
MAX_RATE = 20.0  # requests per second, above which --force is needed
SAFETY_WINDOW = 50  # last requests looked at by the safety stop
TRACKING_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"

CITIES = ["Paris", "Lyon", "Lille", "Marseille", "Bordeaux", "Nantes", "Toulouse",
          "Strasbourg", "Rennes", "Grenoble"]
WAREHOUSES = [
    ("Entrepôt Lyon-Saint-Priest", 45.69810, 4.94420),
    ("Entrepôt Lille-Lesquin", 50.58940, 3.08720),
    ("Entrepôt Marseille-Vitrolles", 43.44960, 5.24830),
]


def parse_duration(text):
    """'90' or '90s', '10m', '1h'; 0 means until stopped."""
    text = text.strip().lower()
    units = {"s": 1, "m": 60, "h": 3600}
    try:
        if text and text[-1] in units:
            return float(text[:-1]) * units[text[-1]]
        return float(text)
    except ValueError:
        raise argparse.ArgumentTypeError(f"invalid duration: {text!r} (e.g. 90s, 10m, 1h)") from None


def percentile(values, fraction):
    if not values:
        return None
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, int(round(fraction * (len(ordered) - 1))))]


def ms(seconds):
    return "-" if seconds is None else f"{seconds * 1000:.0f} ms"


class Client:
    """One kept-alive HTTP(S) connection per worker thread."""

    def __init__(self, base_url, tls_context):
        parts = urlsplit(base_url)
        if parts.scheme not in ("http", "https") or not parts.hostname:
            raise ValueError(f"invalid base URL: {base_url}")
        self.https = parts.scheme == "https"
        self.host = parts.hostname
        self.port = parts.port
        self.prefix = parts.path.rstrip("/")
        self.tls_context = tls_context
        self.local = threading.local()

    def _connection(self):
        """Returns (connection, reused)."""
        conn = getattr(self.local, "conn", None)
        if conn is not None:
            return conn, True
        if self.https:
            conn = http.client.HTTPSConnection(self.host, self.port, timeout=REQUEST_TIMEOUT,
                                               context=self.tls_context)
        else:
            conn = http.client.HTTPConnection(self.host, self.port, timeout=REQUEST_TIMEOUT)
        self.local.conn = conn
        return conn, False

    def _drop(self):
        conn = getattr(self.local, "conn", None)
        if conn is not None:
            conn.close()
        self.local.conn = None

    def request(self, method, path, token=None, body=None):
        """Returns (status or None, parsed JSON body or None, seconds, error text or None)."""
        headers = {"User-Agent": USER_AGENT, "Accept": "application/json"}
        payload = None
        if token:
            headers["Authorization"] = f"Bearer {token}"
        if body is not None:
            payload = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
        start = time.monotonic()
        while True:
            try:
                conn, reused = self._connection()
                conn.request(method, self.prefix + path, body=payload, headers=headers)
                response = conn.getresponse()
                raw = response.read()
                break
            except (http.client.RemoteDisconnected, BrokenPipeError, ConnectionResetError) as error:
                # A kept-alive connection closed by the server while idle: one new attempt.
                self._drop()
                if not reused:
                    return None, None, time.monotonic() - start, f"{type(error).__name__}: {error}"
                start = time.monotonic()
            except (OSError, http.client.HTTPException) as error:
                self._drop()
                return None, None, time.monotonic() - start, f"{type(error).__name__}: {error}"
        elapsed = time.monotonic() - start
        if response.getheader("Connection", "").lower() == "close":
            self._drop()
        try:
            data = json.loads(raw) if raw else None
        except ValueError:
            data = None
        return response.status, data, elapsed, None


class Stats:
    def __init__(self):
        self.lock = threading.Lock()
        self.latencies = defaultdict(list)  # operation -> seconds
        self.outcomes = defaultdict(Counter)  # operation -> status code or "error"
        self.failures = Counter()  # operation -> unexpected outcomes
        self.recent = deque(maxlen=SAFETY_WINDOW)  # True = expected outcome
        self.interval = []  # (seconds, failed) since the last progress line
        self.skipped = 0
        self.first_errors = []

    def record(self, operation, status, seconds, expected, error=None):
        with self.lock:
            if status is not None:  # no answer: no response time
                self.latencies[operation].append(seconds)
            self.outcomes[operation][status if status is not None else "error"] += 1
            if not expected:
                self.failures[operation] += 1
                if len(self.first_errors) < 5:
                    self.first_errors.append(f"{operation}: {error or f'HTTP {status}'}")
            self.recent.append(expected)
            self.interval.append((seconds if status is not None else None, not expected))

    def skip(self):
        with self.lock:
            self.skipped += 1

    def failure_ratio(self):
        with self.lock:
            if len(self.recent) < SAFETY_WINDOW:
                return 0.0
            return self.recent.count(False) / len(self.recent)

    def take_interval(self):
        with self.lock:
            interval, self.interval = self.interval, []
            return interval


class Simulation:
    def __init__(self, args, client, write_token, admin_token):
        self.args = args
        self.client = client
        self.write_token = write_token
        self.admin_token = admin_token
        self.stats = Stats()
        self.lock = threading.Lock()
        self.rng = random.Random(args.random_seed)
        self.seed_parcels = args.seed_parcels
        self.created = []  # tracking numbers created by this run, newest last
        self.active = {}  # tracking number -> current status, while not delivered/returned
        self.run_id = datetime.now().strftime("%Y%m%d-%H%M%S")
        self.counter = 0
        self.stop = threading.Event()
        self.abort_reason = None

    # --- Choice of the next operation -----------------------------------------------------
    def next_operation(self):
        r = self.rng.random()
        if self.write_token and r < self.args.write_ratio:
            with self.lock:
                has_active = bool(self.active)
            # About one creation for three position records: 3 to 5 events per parcel.
            if not has_active or self.rng.random() < 0.3:
                return self.create_parcel
            return self.record_event
        if self.admin_token and self.rng.random() < self.args.admin_ratio:
            return self.admin_list
        if self.rng.random() < self.args.not_found_ratio:
            return self.track_unknown
        return self.track_known

    def known_tracking_number(self):
        with self.lock:
            created = list(self.created[-200:])
        # Recent parcels of this run are looked at more often than the test data set.
        if created and (not self.seed_parcels or self.rng.random() < 0.6):
            return self.rng.choice(created)
        if self.seed_parcels:
            return f"LGT{self.rng.randint(1, self.seed_parcels):09d}"
        return None

    # --- Operations ------------------------------------------------------------------------
    def track_known(self):
        number = self.known_tracking_number()
        if number is None:  # nothing to read yet (production without test data)
            return self.track_unknown()
        status, _, seconds, error = self.client.request("GET", f"/api/parcels/{number}")
        self.stats.record("track", status, seconds, status == 200, error)

    def track_unknown(self):
        number = "LGZ" + "".join(self.rng.choice(TRACKING_ALPHABET) for _ in range(9))
        status, _, seconds, error = self.client.request("GET", f"/api/parcels/{number}")
        self.stats.record("track-unknown", status, seconds, status == 404, error)

    def admin_list(self):
        path = "/api/admin/parcels?limit=20"
        if self.rng.random() < 0.5:
            path += "&search=" + self.rng.choice(CITIES)
        status, _, seconds, error = self.client.request("GET", path, token=self.admin_token)
        self.stats.record("admin-list", status, seconds, status == 200, error)
        self.check_unauthorized(status, "API_ADMIN_TOKEN")

    def create_parcel(self):
        with self.lock:
            self.counter += 1
            n = self.counter
        body = {
            "recipientName": f"Simulation {self.run_id} #{n}",
            "deliveryAddress": f"{n} rue de la Simulation",
            "destinationCity": self.rng.choice(CITIES),
        }
        status, data, seconds, error = self.client.request("POST", "/api/parcels",
                                                           token=self.write_token, body=body)
        self.stats.record("create", status, seconds, status == 201, error)
        self.check_unauthorized(status, "API_WRITE_TOKEN")
        if status == 201 and data and data.get("trackingNumber"):
            with self.lock:
                self.created.append(data["trackingNumber"])
                self.active[data["trackingNumber"]] = "created"

    def next_status(self, current):
        if current == "created":
            return "in_transit"
        if current == "in_transit":  # one to three warehouse scans before the last mile
            return "in_transit" if self.rng.random() < 0.5 else "out_for_delivery"
        return "delivered" if self.rng.random() < 0.95 else "returned"

    def record_event(self):
        with self.lock:
            if not self.active:
                return None
            number = self.rng.choice(list(self.active))
            new_status = self.next_status(self.active[number])
            # Reserved now so that two workers do not move the same parcel at once.
            del self.active[number]
        location, lat, lon = self.rng.choice(WAREHOUSES)
        if new_status in ("out_for_delivery", "delivered", "returned"):
            location = "Tournée de livraison"
        body = {"status": new_status, "location": location,
                "latitude": round(lat + self.rng.uniform(-0.05, 0.05), 5),
                "longitude": round(lon + self.rng.uniform(-0.05, 0.05), 5)}
        status, _, seconds, error = self.client.request(
            "POST", f"/api/parcels/{number}/events", token=self.write_token, body=body)
        self.stats.record("event", status, seconds, status == 201, error)
        self.check_unauthorized(status, "API_WRITE_TOKEN")
        with self.lock:
            if status == 201 and new_status not in ("delivered", "returned"):
                self.active[number] = new_status
            elif status != 201:
                # Not recorded: the parcel keeps its previous status for a later attempt.
                self.active.setdefault(number, "created" if new_status == "in_transit" else "in_transit")
        return None

    def check_unauthorized(self, status, variable):
        if status == 401:
            self.abort(f"HTTP 401: {variable} is not the token of this environment")

    def abort(self, reason):
        if self.abort_reason is None:
            self.abort_reason = reason
        self.stop.set()

    # --- Main loop ---------------------------------------------------------------------------
    def run(self):
        args = self.args
        slots = threading.BoundedSemaphore(args.workers)
        start = time.monotonic()
        end = start + args.duration if args.duration > 0 else None
        next_progress = start + args.progress
        next_send = start
        sent = 0

        def work(operation):
            try:
                operation()
            except Exception as error:  # a bug must not kill the worker silently
                self.stats.record("internal", None, 0.0, False, repr(error))
            finally:
                slots.release()

        with ThreadPoolExecutor(max_workers=args.workers, thread_name_prefix="traffic") as pool:
            while not self.stop.is_set():
                now = time.monotonic()
                if end is not None and now >= end:
                    break
                if now >= next_progress:
                    self.progress(now - start, sent)
                    next_progress += args.progress
                if now < next_send:
                    self.stop.wait(min(next_send - now, 0.5))
                    continue
                # Poisson arrivals around the target rate.
                next_send += self.rng.expovariate(args.rate)
                if not slots.acquire(blocking=False):
                    self.stats.skip()  # every worker busy: skip rather than pile up
                    continue
                pool.submit(work, self.next_operation())
                sent += 1
                if sent >= SAFETY_WINDOW and self.stats.failure_ratio() > args.max_error_ratio:
                    self.abort(f"more than {args.max_error_ratio:.0%} of the last "
                               f"{SAFETY_WINDOW} requests failed")
            self.stop.set()
            # Leaving the "with" block waits for the requests in flight.
        return time.monotonic() - start

    def progress(self, elapsed, sent):
        interval = self.stats.take_interval()
        failed = sum(1 for _, f in interval if f)
        p95 = percentile([s for s, _ in interval if s is not None], 0.95)
        with self.lock:
            created, active = len(self.created), len(self.active)
        print(f"[{datetime.now():%H:%M:%S}] {elapsed:6.0f} s  sent {sent:6d}  "
              f"last {len(interval):4d} req: {failed} failed, p95 {ms(p95)}  "
              f"parcels created {created} (in progress {active})", flush=True)

    def summary(self, elapsed):
        s = self.stats
        total = sum(sum(c.values()) for c in s.outcomes.values())
        print(f"\n== Summary: {total} requests in {elapsed:.0f} s "
              f"({total / elapsed if elapsed else 0:.2f} req/s, target {self.args.rate:g})")
        print(f"{'OPERATION':<14} {'COUNT':>6} {'FAILED':>6} {'P50':>8} {'P95':>8} {'P99':>8} "
              f"{'MAX':>8}  STATUS CODES")
        all_latencies = []
        for operation in sorted(s.outcomes):
            values = s.latencies[operation]
            all_latencies.extend(values)
            count = sum(s.outcomes[operation].values())
            codes = " ".join(f"{k}:{v}" for k, v in sorted(s.outcomes[operation].items(), key=str))
            print(f"{operation:<14} {count:>6} {s.failures[operation]:>6} "
                  f"{ms(percentile(values, 0.5)):>8} {ms(percentile(values, 0.95)):>8} "
                  f"{ms(percentile(values, 0.99)):>8} {ms(max(values, default=None)):>8}  {codes}")
        failed = sum(s.failures.values())
        p95 = percentile(all_latencies, 0.95)
        print(f"{'all':<14} {total:>6} {failed:>6} {ms(percentile(all_latencies, 0.5)):>8} "
              f"{ms(p95):>8} {ms(percentile(all_latencies, 0.99)):>8}")
        if p95 is not None:
            verdict = "within" if p95 < SLO2_P95_SECONDS else "ABOVE"
            print(f"p95 seen by the client: {ms(p95)}, {verdict} the SLO2 objective "
                  f"({ms(SLO2_P95_SECONDS)}; the dashboard measures it in the API, without the network)")
        if self.write_token:
            print(f"Parcels created: {len(self.created)} (recipient \"Simulation {self.run_id} #n\")")
        if s.skipped:
            print(f"Skipped (every worker busy): {s.skipped}, raise --workers or lower --rate")
        for line in s.first_errors:
            print(f"  first errors: {line}")
        if self.abort_reason:
            print(f"Stopped early: {self.abort_reason}")
        return 1 if self.abort_reason else 0


def tls_context(mode, host, port):
    """verify: trusted certificate required; insecure: any certificate (Let's Encrypt
    staging); auto: verify, and fall back to insecure with a warning if it fails."""
    unverified = ssl.create_default_context()
    unverified.check_hostname = False
    unverified.verify_mode = ssl.CERT_NONE  # staging certificate, test traffic only
    if mode == "insecure":
        return unverified
    verified = ssl.create_default_context()
    if mode == "verify":
        return verified
    try:
        with socket.create_connection((host, port), timeout=REQUEST_TIMEOUT) as sock:
            with verified.wrap_socket(sock, server_hostname=host):
                return verified
    except ssl.SSLCertVerificationError as error:
        print(f"Certificate not trusted ({error.verify_message}): probably Let's Encrypt staging, "
              "continuing without verification (--tls verify to refuse).")
        return unverified


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0],
                                     formatter_class=argparse.ArgumentDefaultsHelpFormatter)
    parser.add_argument("--base-url", required=True, help="public address, e.g. https://preprod.example.org")
    parser.add_argument("--rate", type=float, default=2.0, help="target requests per second")
    parser.add_argument("--duration", type=parse_duration, default=parse_duration("0"),
                        help="90s, 10m, 1h; 0 = until Ctrl+C")
    parser.add_argument("--write-ratio", type=float, default=0.2, help="share of writes")
    parser.add_argument("--admin-ratio", type=float, default=0.02,
                        help="share of the reads that list parcels as administrator")
    parser.add_argument("--not-found-ratio", type=float, default=0.03,
                        help="share of the reads of an unknown tracking number (404)")
    parser.add_argument("--seed-parcels", type=int, default=None,
                        help="test parcels LGT000000001..N to read (default: 500 if found, else 0)")
    parser.add_argument("--workers", type=int, default=8, help="requests in flight at most")
    parser.add_argument("--tls", choices=["auto", "verify", "insecure"], default="auto")
    parser.add_argument("--max-error-ratio", type=float, default=0.5,
                        help="safety stop above this share of failures in the last requests")
    parser.add_argument("--progress", type=float, default=30.0, help="seconds between progress lines")
    parser.add_argument("--random-seed", type=int, default=None, help="repeatable sequence")
    parser.add_argument("--force", action="store_true", help=f"allow a rate above {MAX_RATE:g} req/s")
    args = parser.parse_args()

    if args.rate <= 0:
        parser.error("--rate must be positive")
    if args.rate > MAX_RATE and not args.force:
        parser.error(f"--rate above {MAX_RATE:g} req/s: the nodes are small; add --force to confirm")
    for name in ("write_ratio", "admin_ratio", "not_found_ratio", "max_error_ratio"):
        if not 0 <= getattr(args, name) <= 1:
            parser.error(f"--{name.replace('_', '-')} must be between 0 and 1")
    if args.workers < 1 or args.progress <= 0:
        parser.error("--workers and --progress must be positive")

    write_token = os.environ.get("API_WRITE_TOKEN", "")
    admin_token = os.environ.get("API_ADMIN_TOKEN", "")
    if not write_token:
        print("API_WRITE_TOKEN not set: read-only traffic.")

    # Preflight: reachable, certificate, version, test data present.
    parts = urlsplit(args.base_url)
    context = None
    if parts.scheme == "https":
        try:
            context = tls_context(args.tls, parts.hostname, parts.port or 443)
        except OSError as error:
            sys.exit(f"{args.base_url} unreachable: {error}")
    try:
        client = Client(args.base_url, context)
    except ValueError as error:
        parser.error(str(error))
    status, data, _, error = client.request("GET", "/api/version")
    if error and "CERTIFICATE_VERIFY_FAILED" in error:
        sys.exit(f"Certificate not trusted ({error}): --tls auto or insecure for Let's Encrypt staging")
    if status != 200:
        sys.exit(f"{args.base_url}/api/version did not answer 200 ({error or f'HTTP {status}'}): "
                 "is the application deployed?")
    if args.seed_parcels is None:
        found, _, _, _ = client.request("GET", "/api/parcels/LGT000000042")
        args.seed_parcels = 500 if found == 200 else 0

    simulation = Simulation(args, client, write_token, admin_token)
    duration = "until Ctrl+C" if args.duration == 0 else f"for {args.duration:.0f} s"
    print(f"Traffic on {args.base_url} (version {(data or {}).get('version', '?')}), "
          f"{args.rate:g} req/s {duration}: writes {args.write_ratio if write_token else 0:.0%}, "
          f"admin {'on' if admin_token else 'off'}, test parcels read: {args.seed_parcels}. "
          "Ctrl+C to stop.", flush=True)

    def on_signal(signum, _frame):
        print(f"\n{signal.Signals(signum).name}: finishing the requests in flight "
              "(again to quit at once)...", flush=True)
        simulation.stop.set()
        signal.signal(signal.SIGINT, signal.SIG_DFL)
        signal.signal(signal.SIGTERM, signal.SIG_DFL)

    signal.signal(signal.SIGINT, on_signal)
    signal.signal(signal.SIGTERM, on_signal)

    elapsed = simulation.run()
    return simulation.summary(elapsed)


if __name__ == "__main__":
    sys.exit(main())
