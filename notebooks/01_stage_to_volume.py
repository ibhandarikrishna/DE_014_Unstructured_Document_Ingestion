# Databricks notebook source
from pathlib import Path

batch_id = dbutils.widgets.get("batch_id")
if batch_id not in ("history", "clean", "fault"):
    raise ValueError("batch_id must be history, clean or fault")

source = Path(dbutils.widgets.get("dataset_dir"))
landing = Path("/Volumes/krishna_bhandari/bronze/landing")
file_set = "fault" if batch_id == "fault" else "initial"
names = (f"invoices_{file_set}.txt", f"work_orders_{file_set}.jsonl")

# Read both small fixtures before writing either. Never glob the test-only answer key.
inputs = {name: (source / name).read_bytes() for name in names}
spark.sql("CREATE VOLUME IF NOT EXISTS krishna_bhandari.bronze.landing")

for name, content in inputs.items():
    target = landing / name
    if target.exists():
        if target.read_bytes() != content:
            raise FileExistsError(f"Refusing to overwrite different data at {target}")
        print(f"Unchanged: {target}")
        continue

    target.write_bytes(content)
    if target.read_bytes() != content:
        raise IOError(f"Copy verification failed: {target}")
    print(f"Copied {len(content)} bytes to {target}")
