# SPCS Service Function Boilerplate

Deploy any Python function as a Snowflake [Service Function](https://docs.snowflake.com/en/developer-guide/snowpark-container-services/additional-considerations-services-functions)
running on [Snowpark Container Services](https://docs.snowflake.com/en/developer-guide/snowpark-container-services/overview) (SPCS).

**You edit two files. You run one script.**

| Edit | Run |
|------|-----|
| `config.env` (connection, names, pip packages, function signature) | `./scripts/deploy.sh` |
| `docker/app.py` (your Python logic) | |

The deploy script pre-flights your connection, auto-creates the database /
schema / warehouse if you let it, builds and pushes the image, creates the
compute pool, service, and function, waits for the service to be READY, and
runs an optional smoke test.

> Sample / boilerplate code, not an officially supported Snowflake product.
> Review and adapt it for your own environment.

---

## Layout

```
spcs-boilerplate/
├── config.env.example     <- edit this (after copying to config.env)
├── docker/
│   ├── app.py             <- edit this
│   ├── Dockerfile         (pip packages come from config.env; no edits needed)
│   └── spec.yaml          (templated; rendered by deploy.sh)
├── sql/
│   ├── 01_setup.sql       (templated; rendered by deploy.sh)
│   └── 02_cleanup.sql     (templated; rendered by deploy.sh)
└── scripts/
    └── deploy.sh          <- run this
```

## Prerequisites

- **Snowflake CLI v3**: `pip install snowflake-cli`
- **Podman or Docker**: e.g. `brew install podman && podman machine init && podman machine start`
- **A named Snowflake connection** in `~/.snowflake/connections.toml`

Verify your connection works:
```bash
snow connection test -c <your-connection-name>
```

### Required Snowflake privileges

If `AUTO_CREATE_OBJECTS=true` (default), your role must be able to create the
database, schema, and warehouse. Otherwise, set it to `false` and pre-create
those yourself.

Always required on the target schema:

| Privilege | Scope |
|-----------|-------|
| `CREATE COMPUTE POOL` | account |
| `USAGE` | warehouse, database, schema |
| `CREATE IMAGE REPOSITORY` | schema |
| `CREATE STAGE` | schema |
| `CREATE SERVICE` | schema |
| `CREATE FUNCTION` | schema |

`BIND SERVICE ENDPOINT` is **not** required — the generated `spec.yaml` sets
`public: false`, so no public ingress is created.

---

## Quick start

```bash
git clone https://github.com/jordandhill/SnowparkContainerServices_UDF.git
cd SnowparkContainerServices_UDF
cp config.env.example config.env
```

### 1. Edit `config.env`

```bash
SNOW_CONNECTION=default
SF_DATABASE=MY_DATABASE
SF_SCHEMA=MY_SCHEMA
SF_WAREHOUSE=COMPUTE_WH
AUTO_CREATE_OBJECTS=true

SF_FUNCTION_NAME=my_function
SF_FUNCTION_ARGS="x FLOAT"
SF_FUNCTION_RETURN_TYPE=FLOAT

PIP_PACKAGES="scipy numpy"     # space-separated; flask+gunicorn auto-included

COMPUTE_POOL=MY_COMPUTE_POOL
COMPUTE_POOL_INSTANCE=CPU_X64_XS
SERVICE_NAME=my_service
SERVICE_ROUTE=/compute

SMOKE_TEST_SQL="SELECT my_function(1.0)"
```

### 2. Edit `docker/app.py`

Paste your imports and logic into the marked sections. You do **not** need to
touch the Dockerfile — pip packages come from `PIP_PACKAGES` in `config.env`.

```python
from flask import Flask, request, jsonify
from scipy.stats import norm          # <-- your imports

app = Flask(__name__)

@app.route("/compute", methods=["POST"])
def compute():
    rows = request.get_json().get("data", [])
    results = []
    for row in rows:
        row_idx = row[0]
        x = float(row[1])             # <-- unpack your args
        result = norm.cdf(x)          # <-- your logic
        results.append([row_idx, result])
    return jsonify({"data": results})
```

### 3. Run the deploy script

```bash
./scripts/deploy.sh
```

The script will:

0. Test your Snowflake connection
1. Pre-flight: create database / schema / warehouse if allowed
2. Create the image repository
3. Detect the registry URL
4. Build the image (`linux/amd64`, with your `PIP_PACKAGES`)
5. Push to the Snowflake registry
6. Upload `spec.yaml`, create compute pool, service, and function
7. Poll `SYSTEM$GET_SERVICE_STATUS` until READY, then run `SMOKE_TEST_SQL`

### Timeline

Typical first-time run: **~5 minutes** total.

| Phase | Approx time |
|-------|-------------|
| Image build + push | 1-2 min |
| First-time compute-pool provision | 2-3 min |
| Service start + READY | 30-60 s |
| Smoke test | < 1 s |

Subsequent re-runs (script is idempotent) are faster because the pool and
image repo already exist.

---

## Other commands

```bash
./scripts/deploy.sh --dry-run           # show rendered pre-flight + SQL + spec
./scripts/deploy.sh --cleanup           # drop function, service, pool, repo, stage
./scripts/deploy.sh --cleanup --deep    # also drop the warehouse
```

## Multi-argument functions

`config.env`:
```bash
SF_FUNCTION_ARGS="a FLOAT, b FLOAT, c VARCHAR"
```

`docker/app.py`:
```python
a = float(row[1])
b = float(row[2])
c = str(row[3])
```

## Array arguments

`config.env`:
```bash
SF_FUNCTION_ARGS="returns ARRAY"
SF_FUNCTION_RETURN_TYPE=FLOAT
```

`docker/app.py`:
```python
returns = row[1]  # already a Python list
result = sum(returns) / len(returns)
```

## Why SPCS instead of a Python UDF?

Python UDFs reload packages (scipy, pandas, numpy, torch, ...) on every
query — typically 2-4 seconds of overhead before your code even runs. An SPCS
service function keeps packages pre-loaded in a container, so latency is
dominated by HTTP round-trips rather than import time.

The numbers below are **representative** from one internal workload
(a moderately heavy pandas + scipy + numpy function on `CPU_X64_XS`). Your
results will vary significantly with package weight, row shape, and instance
family.

| Scenario | Python UDF | SPCS Service Fn |
|----------|-----------|----------------|
| 1 row    | ~2.4s     | ~0.07s         |
| 100 rows | ~2.3s     | ~0.18s         |
| 10K rows | ~3.2s     | ~10.2s         |

Rule of thumb: SPCS wins for interactive / low-cardinality queries; a Python
UDF wins at bulk scale once HTTP serialization dominates.

## What this repo does NOT do

- Tune autoscaling (`MIN_NODES` / `MAX_NODES` / `MAX_INSTANCES` are all `1`).
- Configure GPU or large-memory instance families.
- Provision network policies or external access integrations.
- Bootstrap roles or grants.

## Troubleshooting

**`snow connection test` fails**
Fix your connection before deploying. `snow connection list` shows available
connections, `snow connection add` creates a new one.

**`unable to retrieve auth token` during image push (Podman)**
The deploy script automatically handles the Docker Desktop `credsStore`
incompatibility by temporarily patching `~/.docker/config.json` and restoring
it after push.

**Service stuck at `PENDING` / not reaching `READY`**
The compute pool must reach `ACTIVE` / `IDLE` before the service can start.
First-time provisioning can take 2-3 minutes. Check with:
```sql
DESCRIBE COMPUTE POOL MY_COMPUTE_POOL;
SELECT SYSTEM$GET_SERVICE_STATUS('MY_DATABASE.MY_SCHEMA.my_service');
```

**UDF / service-function timeout on an interactive warehouse**
Interactive warehouses enforce a ~5s statement timeout. Use a standard
warehouse in `SF_WAREHOUSE` while testing.

**`CREATE SERVICE` fails with privilege errors**
See the privilege table above. The most commonly missing grant is
`CREATE SERVICE` on the target schema.

## License

Apache-2.0. See [LICENSE](LICENSE).
