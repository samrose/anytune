"""Bayesian optimization with Random Forest surrogate.

Port of pgtune's holistic/optimizer.py, generalized for any parameter space.
"""


def run_optimization(request):
    """Run optimization: build search space, generate suggestions.

    The optimizer suggests configs which Elixir scores via the Tunable callback.
    This function handles the suggest side; tell/feedback happens on subsequent calls.
    """
    from skopt import Optimizer
    from skopt.space import Real, Integer, Categorical

    dimensions_data = request.get("dimensions", [])
    n_iterations = request.get("n_iterations", 50)
    n_initial_points = request.get("n_initial_points", 10)
    prior_observations = request.get("prior_observations", [])

    # Build dimensions
    dimensions = []
    for dim in dimensions_data:
        name = dim["name"]
        dim_type = dim["type"]

        if dim_type == "float":
            prior = dim.get("prior", "uniform")
            dimensions.append(Real(dim["low"], dim["high"], name=name, prior=prior))
        elif dim_type == "integer":
            prior = dim.get("prior", "uniform")
            dimensions.append(Integer(dim["low"], dim["high"], name=name, prior=prior))
        elif dim_type == "categorical":
            dimensions.append(Categorical(dim["choices"], name=name))

    if not dimensions:
        return {"error": "no dimensions provided"}

    optimizer = Optimizer(
        dimensions=dimensions,
        base_estimator="RF",
        acq_func="EI",
        n_initial_points=n_initial_points,
        random_state=42,
    )

    # Feed prior observations
    for obs in prior_observations:
        vector = obs["vector"]
        score = obs["score"]
        optimizer.tell(vector, -score)  # skopt minimizes

    # Generate suggestions
    suggestions = []
    for _ in range(min(n_iterations, 5)):
        vector = optimizer.ask()
        config = {}
        for i, dim in enumerate(dimensions_data):
            val = vector[i]
            # Convert numpy types to Python native for JSON serialization
            if hasattr(val, 'item'):
                val = val.item()
            config[dim["name"]] = val
        suggestions.append({"vector": [v.item() if hasattr(v, 'item') else v for v in vector], "config": config})

    return {"suggestions": suggestions}
