"""E-Divisive change point detection using Apache Otava.

Port of pgtune's detection/otava_batch.py, generalized for any metric time series.
"""

import numpy as np


def run_edivisive(request):
    """Run E-Divisive change point detection on a time series.

    Args (in request):
        values: List of numeric values (time-ordered)
        min_magnitude: Minimum magnitude for significant change points (default 0.10)

    Returns:
        Dict with change_points list and trend_direction.
    """
    values_list = request.get("values", [])
    min_magnitude = request.get("min_magnitude", 0.10)

    if len(values_list) < 10:
        return {
            "change_points": [],
            "trend_direction": "stable",
            "baseline_shift_recommended": False,
        }

    values = np.array(values_list, dtype=float)

    # Detect change points
    change_points = detect_change_points(values, min_magnitude)

    # Detect trend
    trend_direction = detect_trend(values)

    baseline_shift_recommended = len(change_points) > 0 or trend_direction != "stable"

    return {
        "change_points": change_points,
        "trend_direction": trend_direction,
        "baseline_shift_recommended": baseline_shift_recommended,
    }


def detect_change_points(values, min_magnitude):
    """Detect change points using otava E-Divisive algorithm."""
    try:
        from otava.analysis import compute_change_points

        result = compute_change_points(values)

        # Handle different return types from compute_change_points
        if isinstance(result, tuple):
            change_point_objs = result[0] if result else []
        else:
            change_point_objs = result if result else []

        change_points = []
        for cp_obj in change_point_objs:
            if hasattr(cp_obj, "index"):
                idx = cp_obj.index
                p_value = None
                if hasattr(cp_obj, "stats") and hasattr(cp_obj.stats, "pvalue"):
                    p_value = cp_obj.stats.pvalue
            else:
                idx = int(cp_obj)
                p_value = None

            if 0 < idx < len(values):
                before_mean = float(np.mean(values[:idx]))
                after_mean = float(np.mean(values[idx:]))

                if before_mean != 0:
                    magnitude = abs(after_mean - before_mean) / abs(before_mean)
                else:
                    magnitude = 0.0

                if magnitude >= min_magnitude:
                    change_points.append({
                        "index": idx,
                        "magnitude": magnitude,
                        "p_value": p_value,
                        "before_mean": before_mean,
                        "after_mean": after_mean,
                    })

        return change_points

    except ImportError:
        # otava not available, return empty
        return []
    except Exception as e:
        return [{"error": str(e)}]


def detect_trend(values):
    """Detect gradual trend by comparing first and last portions."""
    n = len(values)
    if n < 5:
        return "stable"

    first_chunk = values[: n // 5]
    last_chunk = values[-n // 5:]

    first_mean = float(np.mean(first_chunk))
    last_mean = float(np.mean(last_chunk))

    if first_mean == 0:
        return "stable"

    change = (last_mean - first_mean) / first_mean

    if change > 0.10:
        return "gradual_improvement"
    elif change < -0.10:
        return "gradual_degradation"
    else:
        return "stable"
