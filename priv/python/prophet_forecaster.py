"""Prophet-based time series forecasting.

Port of pgtune's otava/forecaster.py, generalized for any metric.
Consumer provides historical data; Anytune runs the forecast.
"""

import pandas as pd


def run_forecast(request):
    """Run Prophet forecast on a time series.

    Args (in request):
        timestamps: List of ISO 8601 timestamp strings
        values: List of numeric values corresponding to timestamps
        periods: Number of future periods to forecast (default 24)
        freq: Frequency string for Prophet ('H' for hourly, 'D' for daily, etc.)

    Returns:
        Dict with forecast list containing yhat, yhat_lower, yhat_upper, ds.
    """
    try:
        from prophet import Prophet
    except ImportError:
        return {"error": "prophet not installed"}

    timestamps = request.get("timestamps", [])
    values = request.get("values", [])
    periods = request.get("periods", 24)
    freq = request.get("freq", "H")

    if len(timestamps) < 24:
        return {"error": "insufficient data (need at least 24 data points)"}

    if len(timestamps) != len(values):
        return {"error": "timestamps and values must have same length"}

    # Build DataFrame in Prophet format
    df = pd.DataFrame({"ds": pd.to_datetime(timestamps), "y": values})

    # Train Prophet model
    model = Prophet(
        daily_seasonality=True,
        weekly_seasonality=True,
        yearly_seasonality=False,
        changepoint_prior_scale=0.05,
    )
    model.fit(df)

    # Make future DataFrame
    future = model.make_future_dataframe(periods=periods, freq=freq)
    forecast = model.predict(future)

    # Return only the forecast portion (beyond training data)
    forecast_rows = forecast.tail(periods)

    results = []
    for _, row in forecast_rows.iterrows():
        results.append({
            "ds": row["ds"].isoformat(),
            "yhat": float(row["yhat"]),
            "yhat_lower": float(row["yhat_lower"]),
            "yhat_upper": float(row["yhat_upper"]),
        })

    return {"forecast": results}
