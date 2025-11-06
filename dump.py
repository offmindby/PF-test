"""
Download Hackattic backup_restore problem JSON, base64-decode its "dump" field,
and if it's gzip-compressed, decompress it. Also supports querying a local
PostgreSQL DB for alive SSNs and submitting them as a JSON payload.

Usage:
	python assessments/PressFire/dump.py --mode dump   --token <ACCESS_TOKEN>
	python assessments/PressFire/dump.py --mode submit --token <ACCESS_TOKEN>

Outputs (fixed names in current directory):
- dump.sql       : If decoded bytes are gzip-compressed, the decompressed content
"""

from __future__ import annotations

import argparse
import base64
import gzip
import json
import sys
from pathlib import Path
from typing import Any, Dict
from urllib import parse, request, error
import psycopg


HACKATTIC_URL = "https://hackattic.com/challenges/backup_restore/problem"
HACKATTIC_SOLVE_URL = "https://hackattic.com/challenges/backup_restore/solve"

DB_CONFIG = {
	"host": "localhost",
	"port": 55432,
	"user": "postgres",
	"password": "mypassword",
	"dbname": "postgres",
}

SQL_ALIVE_SSNS = "SELECT ssn FROM public.criminal_records WHERE status = 'alive';"

def fetch_alive_ssns() -> list[str]:
	"""Connect to local Postgres and return list of SSNs with status='alive'."""
	rows: list[str] = []
	with psycopg.connect(**DB_CONFIG) as conn:
		with conn.cursor() as cur:
			cur.execute(SQL_ALIVE_SSNS)
			for (ssn,) in cur.fetchall():
				rows.append(str(ssn))
	return rows

def post_solution(token: str, payload: Dict[str, Any], timeout: float = 15.0) -> Dict[str, Any]:
	"""POST the solution JSON to Hackattic's solve endpoint and return response JSON."""
	url = f"{HACKATTIC_SOLVE_URL}?playground=1&access_token={parse.quote(token)}"
	data = json.dumps(payload).encode("utf-8")
	req = request.Request(
		url,
		data=data,
		headers={"Content-Type": "application/json"},
		method="POST",
	)
	try:
		with request.urlopen(req, timeout=timeout) as resp:
			resp_data = resp.read()
			# Response is typically JSON
			return json.loads(resp_data.decode("utf-8"))
	except error.HTTPError as e:
		raise RuntimeError(f"HTTP error {e.code} on solve: {e.reason}") from e
	except error.URLError as e:
		raise RuntimeError(f"Network error on solve: {e.reason}") from e

def fetch_problem_json(token: str, timeout: float = 15.0) -> Dict[str, Any]:
	"""Fetch the problem JSON from Hackattic using the provided access token."""
	if not token:
		raise ValueError("Access token is required")

	url = f"{HACKATTIC_URL}?access_token={parse.quote(token)}"
	req = request.Request(url, method="GET")

	try:
		with request.urlopen(req, timeout=timeout) as resp:
			if resp.status != 200:
				raise RuntimeError(f"HTTP {resp.status}: failed to fetch problem JSON")
			data = resp.read()
	except error.HTTPError as e:
		raise RuntimeError(f"HTTP error {e.code}: {e.reason}") from e
	except error.URLError as e:
		raise RuntimeError(f"Network error: {e.reason}") from e

	try:
		return json.loads(data.decode("utf-8"))
	except json.JSONDecodeError as e:
		raise RuntimeError(f"Failed to parse JSON: {e}") from e


def decode_dump_field(problem: Dict[str, Any]) -> bytes:
	"""Extract and base64-decode the 'dump' field from the problem JSON."""
	if "dump" not in problem:
		raise KeyError("JSON does not contain 'dump' field")
	dump_b64 = problem["dump"]
	if not isinstance(dump_b64, str):
		raise TypeError("'dump' field is not a base64 string")

	try:
		return base64.b64decode(dump_b64, validate=True)
	except Exception as e:
		raise ValueError("Failed to base64-decode 'dump' field") from e


def run_dump_flow(token: str) -> int:
	"""Fetch JSON, decode base64 dump, and save outputs to disk."""
	try:
		problem = fetch_problem_json(token)
	except Exception as e:
		print(f"Error: {e}", file=sys.stderr)
		return 1

	# Decode 'dump'
	try:
		dump_bytes = decode_dump_field(problem)
	except Exception as e:
		print(f"Error: {e}", file=sys.stderr)
		return 1

	print(f"Decoded dump: {len(dump_bytes)} bytes")

	try:
		is_gzip = len(dump_bytes) >= 2 and dump_bytes[0:2] == b"\x1f\x8b"
		if is_gzip:
			decompressed = gzip.decompress(dump_bytes)
			print(f"Gzip detected. Decompressed size: {len(decompressed)} bytes")
			out_decomp = Path("dump.sql")
			try:
				out_decomp.write_bytes(decompressed)
				print(f"Saved decompressed content to {out_decomp.resolve()}")
			except Exception as e:
				print(f"Warning: failed to save decompressed content to {out_decomp}: {e}", file=sys.stderr)
		else:
			print("Decoded dump is not gzip-compressed (no 1f 8b magic)")
	except Exception as e:
		print(f"Warning: failed to decompress gzip content: {e}", file=sys.stderr)

	return 0


def run_submit_flow(token: str) -> int:
	"""Query DB, build payload, save locally, and POST to Hackattic."""
	try:
		alive_ssns = fetch_alive_ssns()
		print(f"Fetched {len(alive_ssns)} alive SSNs from database")
	except Exception as e:
		print(f"Error fetching SSNs from DB: {e}", file=sys.stderr)
		return 1

	payload = {"alive_ssns": alive_ssns}
	try:
		resp_json = post_solution(token, payload)
		print("POSTed solution. Response:")
		print(json.dumps(resp_json, indent=2))
	except Exception as e:
		print(f"Error posting solution: {e}", file=sys.stderr)
		return 1
	return 0

def main(argv: list[str] | None = None) -> int:
	parser = argparse.ArgumentParser(description="Hackattic backup_restore helper")
	parser.add_argument("--mode", required=True, choices=["dump", "submit"], help="Which action to run")
	parser.add_argument("--token", required=True, help="Hackattic access token")
	args = parser.parse_args(argv)

	if args.mode == "dump":
		return run_dump_flow(args.token)
	elif args.mode == "submit":
		return run_submit_flow(args.token)
	else:
		print("Unknown mode", file=sys.stderr)
		return 1

if __name__ == "__main__":
	main()
