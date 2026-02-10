"""Universal Scalability Law (USL) behavior model.

Port of pgtune's otava/usl_model.py, generalized.

USL formula:
    Throughput(N) = N / (1 + alpha*(N-1) + beta*N*(N-1))

Where:
    N = concurrency / load level
    alpha = contention coefficient
    beta = coherency coefficient

Consumer provides (concurrency, throughput) observations;
Anytune fits the model and returns predictions.
"""

import numpy as np
from scipy.optimize import curve_fit


def usl_function(n, alpha, beta):
    """USL throughput model."""
    return n / (1 + alpha * (n - 1) + beta * n * (n - 1))


def run_usl(request):
    """Run USL model fitting and/or prediction.

    Args (in request):
        action: "fit" or "predict" or "deviation"
        concurrency: List of concurrency values (for fit)
        throughput: List of throughput values (for fit)
        predict_concurrency: Concurrency level to predict for
        actual_throughput: Actual throughput for deviation calculation
        alpha: Pre-fitted alpha (for predict/deviation)
        beta: Pre-fitted beta (for predict/deviation)

    Returns:
        Dict with fitted params or prediction results.
    """
    action = request.get("action", "fit")

    if action == "fit":
        return fit(request)
    elif action == "predict":
        return predict(request)
    elif action == "deviation":
        return deviation(request)
    else:
        return {"error": f"unknown USL action: {action}"}


def fit(request):
    """Fit USL parameters to observed data."""
    concurrency = np.array(request.get("concurrency", []), dtype=float)
    throughput = np.array(request.get("throughput", []), dtype=float)

    if len(concurrency) < 5:
        return {"error": "insufficient data (need at least 5 points)"}

    if len(concurrency) != len(throughput):
        return {"error": "concurrency and throughput must have same length"}

    # Normalize throughput for fitting
    max_throughput = float(np.max(throughput))
    if max_throughput <= 0:
        return {"error": "throughput must be positive"}

    normalized = throughput / max_throughput

    try:
        popt, _ = curve_fit(
            usl_function,
            concurrency,
            normalized,
            p0=[0.1, 0.01],
            bounds=([0, 0], [1, 0.1]),
            maxfev=1000,
        )
        alpha, beta = float(popt[0]), float(popt[1])

        # Calculate R-squared
        predicted = usl_function(concurrency, alpha, beta)
        ss_res = float(np.sum((normalized - predicted) ** 2))
        ss_tot = float(np.sum((normalized - np.mean(normalized)) ** 2))
        r_squared = 1 - (ss_res / ss_tot) if ss_tot > 0 else 0.0

        return {
            "alpha": alpha,
            "beta": beta,
            "r_squared": r_squared,
            "max_throughput": max_throughput,
            "samples_used": len(concurrency),
        }

    except Exception as e:
        return {"error": f"USL fit failed: {str(e)}"}


def predict(request):
    """Predict throughput for a given concurrency level."""
    alpha = request.get("alpha", 0.1)
    beta = request.get("beta", 0.01)
    max_throughput = request.get("max_throughput", 1.0)
    predict_concurrency = request.get("predict_concurrency", 1)

    n = np.array([predict_concurrency], dtype=float)
    normalized = float(usl_function(n, alpha, beta)[0])
    predicted = normalized * max_throughput

    return {"predicted_throughput": predicted, "concurrency": predict_concurrency}


def deviation(request):
    """Calculate deviation of actual from expected throughput."""
    alpha = request.get("alpha", 0.1)
    beta = request.get("beta", 0.01)
    max_throughput = request.get("max_throughput", 1.0)
    concurrency = request.get("predict_concurrency", 1)
    actual = request.get("actual_throughput", 0.0)

    n = np.array([concurrency], dtype=float)
    expected = float(usl_function(n, alpha, beta)[0]) * max_throughput

    if expected <= 0:
        dev = 0.0
    else:
        dev = (actual - expected) / expected

    return {"deviation": dev, "expected": expected, "actual": actual}
