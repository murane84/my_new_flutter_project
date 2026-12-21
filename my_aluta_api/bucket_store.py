"""The object store (a Railway bucket, S3-compatible) for big files.

A tenth of the price of the database's disk, and phones send and fetch there
directly with short-lived signed addresses, so big files never pass through
this server.

Set by the variables Railway's bucket gives ("Add to Service" on its
Credentials tab): BUCKET, ACCESS_KEY_ID, SECRET_ACCESS_KEY, REGION, ENDPOINT.
Without them the store is off and everything built on it says so.
"""
import os
import threading

URL_SECONDS = 3600  # how long a signed address works

_lock = threading.Lock()
_client = None


def _env(name: str) -> str:
    return (os.getenv(name) or "").strip()


def on() -> bool:
    return all(_env(n) for n in
               ("BUCKET", "ACCESS_KEY_ID", "SECRET_ACCESS_KEY", "ENDPOINT"))


def _s3():
    global _client
    with _lock:
        if _client is None:
            import boto3
            from botocore.config import Config
            _client = boto3.client(
                "s3",
                endpoint_url=_env("ENDPOINT"),
                region_name=_env("REGION") or "auto",
                aws_access_key_id=_env("ACCESS_KEY_ID"),
                aws_secret_access_key=_env("SECRET_ACCESS_KEY"),
                config=Config(
                    signature_version="s3v4",
                    # "path" only for a bucket whose Credentials tab says so.
                    s3={"addressing_style": _env("BUCKET_STYLE") or "virtual"},
                    connect_timeout=5, read_timeout=60,
                    max_pool_connections=40,
                    retries={"max_attempts": 2},
                    # (AWS's own extra checksums: other stores may refuse them,
                    # and a phone couldn't add them to a signed upload.)
                    request_checksum_calculation="when_required",
                    response_checksum_validation="when_required",
                ),
            )
        return _client


def put_url(key: str, size: int) -> str:
    """An address that takes exactly [size] bytes (the size is signed)."""
    return _s3().generate_presigned_url(
        "put_object",
        Params={"Bucket": _env("BUCKET"), "Key": key, "ContentLength": int(size)},
        ExpiresIn=URL_SECONDS)


def get_url(key: str) -> str:
    return _s3().generate_presigned_url(
        "get_object", Params={"Bucket": _env("BUCKET"), "Key": key},
        ExpiresIn=URL_SECONDS)


def size_of(key: str):
    """Bytes stored under [key], or None when nothing is there. Raises when
    the store can't be asked."""
    from botocore.exceptions import ClientError
    try:
        return int(_s3().head_object(Bucket=_env("BUCKET"), Key=key)["ContentLength"])
    except ClientError as e:
        if str(e.response.get("Error", {}).get("Code")) in ("404", "NoSuchKey", "NotFound"):
            return None
        raise


def put(key: str, body, size: int) -> None:
    """Keep [size] bytes of [body] (bytes or an open file) under [key]."""
    _s3().put_object(Bucket=_env("BUCKET"), Key=key, Body=body,
                     ContentLength=int(size))


def read(key: str, start: int, end: int):
    """Bytes [start]..[end] of [key], piece by piece."""
    body = _s3().get_object(Bucket=_env("BUCKET"), Key=key,
                            Range=f"bytes={start}-{end}")["Body"]
    try:
        yield from body.iter_chunks(256 * 1024)
    finally:
        body.close()


def listing(prefix: str):
    """(name, last changed) of everything under [prefix]."""
    pages = _s3().get_paginator("list_objects_v2").paginate(
        Bucket=_env("BUCKET"), Prefix=prefix)
    for page in pages:
        for o in page.get("Contents", []):
            yield o["Key"], o["LastModified"]


def delete(key: str) -> None:
    """(Deleting what isn't there is fine.)"""
    _s3().delete_object(Bucket=_env("BUCKET"), Key=key)
