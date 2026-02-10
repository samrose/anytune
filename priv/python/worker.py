"""Anytune Python worker.

Long-lived process that communicates via JSON over stdin/stdout.
Handles optimization, forecasting, change point detection, and USL modeling.
"""

import sys
import json


def handle_ping(request):
    return {"status": "pong"}


def handle_optimize(request):
    from optimizer import run_optimization
    return run_optimization(request)


def handle_edivisive(request):
    from edivisive import run_edivisive
    return run_edivisive(request)


def handle_forecast(request):
    from prophet_forecaster import run_forecast
    return run_forecast(request)


def handle_usl(request):
    from usl_model import run_usl
    return run_usl(request)


HANDLERS = {
    "ping": handle_ping,
    "optimize": handle_optimize,
    "edivisive": handle_edivisive,
    "forecast": handle_forecast,
    "usl": handle_usl,
}


def main():
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue

        request_id = None
        try:
            request = json.loads(line)
            request_id = request.get("id")
            command = request.get("command", "")
            handler = HANDLERS.get(command)

            if handler:
                result = handler(request)
                response = {"ok": True, "id": request_id, "result": result}
            else:
                response = {"ok": False, "id": request_id, "error": f"unknown command: {command}"}

        except Exception as e:
            response = {"ok": False, "id": request_id, "error": str(e)}

        sys.stdout.write(json.dumps(response) + "\n")
        sys.stdout.flush()


if __name__ == "__main__":
    main()
