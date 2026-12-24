#!/usr/bin/env python3
"""Drosselnde TCP-Weiche zum Messen ohne Administratorrechte.

Nimmt eine Verbindung an, verbindet zum Ziel und reicht beide Richtungen durch. Die Richtung
Ziel -> Client (das Bild vom Host zum Viewer) wird auf eine Datenrate begrenzt, indem die Weiche
nur so schnell vom Ziel liest. Der Host sieht dadurch denselben Rueckstau wie an einer langsamen Leitung.

  throttle-relay.py --listen 127.0.0.1:7461 --target 127.0.0.1:7460 --plan 0:0,30:2000,60:0

--plan: <sekunde>:<kbit/s>, ab der Sekunde nach Verbindungsaufbau gilt die Rate; 0 = ungedrosselt.
"""
import argparse
import asyncio
import socket
import sys
import time


def parse_endpoint(text):
    host, port = text.rsplit(":", 1)
    return host, int(port)


def parse_plan(text):
    plan = []
    for step in text.split(","):
        second, kbit = step.split(":")
        plan.append((float(second), int(kbit)))
    return sorted(plan)


class Shaper:
    def __init__(self, plan):
        self.plan = plan
        self.started = time.monotonic()
        self.allowance = 0.0
        self.last = self.started
        self.relayed = 0

    def rate(self):
        elapsed = time.monotonic() - self.started
        current = 0
        for second, kbit in self.plan:
            if elapsed >= second:
                current = kbit
        return current

    async def take(self, wanted):
        """Liefert, wie viele Bytes jetzt gelesen werden duerfen (wartet, bis es mindestens eines ist)."""
        while True:
            kbit = self.rate()
            if kbit == 0:
                self.last = time.monotonic()
                self.allowance = 0.0
                return wanted
            now = time.monotonic()
            per_second = kbit * 1000 / 8
            # Hoechstens 50 ms ansparen: eine langsame Leitung hat auch keinen Vorrat.
            self.allowance = min(self.allowance + (now - self.last) * per_second, per_second * 0.05)
            self.last = now
            if self.allowance >= 1:
                granted = int(min(wanted, self.allowance))
                self.allowance -= granted
                return granted
            await asyncio.sleep(0.005)


async def pump_shaped(reader, writer, shaper):
    try:
        while True:
            granted = await shaper.take(16 * 1024)
            data = await reader.read(granted)
            if not data:
                break
            if len(data) < granted and shaper.rate() != 0:
                shaper.allowance += granted - len(data)
            shaper.relayed += len(data)
            writer.write(data)
            await writer.drain()
    except (ConnectionError, OSError):
        pass
    finally:
        writer.close()


async def pump(reader, writer):
    try:
        while True:
            data = await reader.read(64 * 1024)
            if not data:
                break
            writer.write(data)
            await writer.drain()
    except (ConnectionError, OSError):
        pass
    finally:
        writer.close()


async def report(shaper):
    second = 0
    while True:
        await asyncio.sleep(1)
        second += 1
        relayed, shaper.relayed = shaper.relayed, 0
        limit = shaper.rate()
        print(f"t={second}s  link {'open' if limit == 0 else str(limit) + ' kbit/s'}  relayed {relayed * 8 // 1000} kbit/s",
              flush=True)


async def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--listen", required=True)
    parser.add_argument("--target", required=True)
    parser.add_argument("--plan", default="0:0")
    parser.add_argument("--rcvbuf", type=int, default=0, help="SO_RCVBUF zum Ziel in Bytes (0 = System)")
    args = parser.parse_args()
    listen_host, listen_port = parse_endpoint(args.listen)
    target_host, target_port = parse_endpoint(args.target)
    plan = parse_plan(args.plan)

    async def handle(client_reader, client_writer):
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        if args.rcvbuf:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, args.rcvbuf)
        sock.setblocking(False)
        try:
            await asyncio.get_running_loop().sock_connect(sock, (target_host, target_port))
            # Kleiner Lesepuffer in asyncio, sonst saugt die Weiche selbst vor.
            target_reader, target_writer = await asyncio.open_connection(sock=sock, limit=16 * 1024)
        except OSError as error:
            print(f"target not reachable: {error}", flush=True)
            client_writer.close()
            return
        print("connected", flush=True)
        shaper = Shaper(plan)
        reporter = asyncio.create_task(report(shaper))
        await asyncio.gather(
            pump_shaped(target_reader, client_writer, shaper),
            pump(client_reader, target_writer))
        reporter.cancel()
        print("disconnected", flush=True)

    server = await asyncio.start_server(handle, listen_host, listen_port)
    print(f"relay {args.listen} -> {args.target}  plan {args.plan}", flush=True)
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        sys.exit(0)
