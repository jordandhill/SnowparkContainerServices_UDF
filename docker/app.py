from flask import Flask, request, jsonify

# =============================================
# YOUR IMPORTS HERE
# =============================================
# Example:
# import numpy as np
# from scipy.stats import norm
# =============================================

app = Flask(__name__)

# =============================================
# STARTUP CODE (runs once when container starts)
# =============================================
# Load models, warm caches, pre-compute constants here.
# Example:
# model = load_my_model("weights.bin")
# =============================================


@app.route("/compute", methods=["POST"])
def compute():
    """
    Snowflake sends:  {"data": [[row_idx, arg1, arg2, ...], ...]}
    You return:       {"data": [[row_idx, result], ...]}
    """
    rows = request.get_json().get("data", [])
    results = []

    for row in rows:
        row_idx = row[0]

        # =============================================
        # YOUR LOGIC HERE
        # =============================================
        # Unpack args starting at row[1]:
        #   x = float(row[1])
        #   result = norm.cdf(x)
        #
        # Multi-arg example:
        #   a, b = float(row[1]), float(row[2])
        #   result = a * b
        #
        # Array arg example:
        #   arr = row[1]  # already a Python list
        #   result = sum(arr) / len(arr)
        # =============================================
        result = row[1]  # <-- replace this line
        # =============================================

        results.append([row_idx, result])

    return jsonify({"data": results})


@app.route("/health", methods=["GET"])
def health():
    return jsonify({"status": "ok"})


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=8080)
