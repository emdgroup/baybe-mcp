"""Tests for the BayBE MCP server tools."""

from __future__ import annotations

import json

import pandas as pd
import pytest
from baybe.objectives.single import SingleTargetObjective
from baybe.parameters.numerical import NumericalDiscreteParameter
from baybe.searchspace.core import SearchSpace
from baybe.serialization.core import converter
from baybe.targets.numerical import NumericalTarget

from baybe_mcp.server import predict, recommend, validate

# ---------------------------------------------------------------------------
# Fixtures: reusable serialized BayBE objects
# ---------------------------------------------------------------------------

SEARCHSPACE_JSON = json.dumps(
    {
        "type": "SearchSpace",
        "constructor": "from_product",
        "parameters": [
            {
                "type": "NumericalDiscreteParameter",
                "name": "x1",
                "values": [1.0, 2.0, 3.0, 4.0, 5.0],
            },
            {
                "type": "NumericalDiscreteParameter",
                "name": "x2",
                "values": [10.0, 20.0, 30.0],
            },
        ],
    }
)

OBJECTIVE_JSON = json.dumps(
    {
        "type": "SingleTargetObjective",
        "target": {
            "type": "NumericalTarget",
            "name": "y",
            "transformation": {"type": "IdentityTransformation"},
            "minimize": False,
        },
    }
)


# ---------------------------------------------------------------------------
# validate tool tests
# ---------------------------------------------------------------------------


class TestValidate:
    def test_valid_parameter(self):
        config = json.dumps(
            {
                "type": "NumericalDiscreteParameter",
                "name": "temperature",
                "values": [100.0, 150.0, 200.0],
            }
        )
        result = json.loads(validate(config))
        assert result["valid"] is True

    def test_valid_searchspace(self):
        result = json.loads(validate(SEARCHSPACE_JSON))
        assert result["valid"] is True

    def test_valid_objective(self):
        result = json.loads(validate(OBJECTIVE_JSON))
        assert result["valid"] is True

    def test_invalid_json(self):
        result = json.loads(validate("not valid json {{{"))
        assert result["valid"] is False
        assert "Invalid JSON" in result["message"]

    def test_missing_type_field(self):
        config = json.dumps({"name": "x", "values": [1, 2, 3]})
        result = json.loads(validate(config))
        assert result["valid"] is False
        assert "type" in result["message"]

    def test_unknown_type(self):
        config = json.dumps({"type": "NonExistentClass", "name": "x"})
        result = json.loads(validate(config))
        assert result["valid"] is False
        assert "Unknown BayBE type" in result["message"]

    def test_invalid_config_values(self):
        # NumericalDiscreteParameter requires non-empty values
        config = json.dumps(
            {
                "type": "NumericalDiscreteParameter",
                "name": "x",
                "values": [],
            }
        )
        result = json.loads(validate(config))
        assert result["valid"] is False
        assert "message" in result


# ---------------------------------------------------------------------------
# recommend tool tests
# ---------------------------------------------------------------------------


class TestRecommend:
    def test_recommend_without_measurements(self):
        """Initial recommendation (no measurements) should work with default recommender."""
        result_str = recommend(
            batch_size=2,
            searchspace_json=SEARCHSPACE_JSON,
            objective_json=OBJECTIVE_JSON,
        )
        result = json.loads(result_str)
        # Should be a list of dicts (records format)
        assert isinstance(result, list)
        assert len(result) == 2
        # Each record should contain the parameter columns
        assert "x1" in result[0]
        assert "x2" in result[0]

    def test_recommend_with_measurements_records(self):
        """Recommendation with measurements in records format."""
        measurements = json.dumps(
            [
                {"x1": 1.0, "x2": 10.0, "y": 0.5},
                {"x1": 3.0, "x2": 20.0, "y": 0.8},
            ]
        )
        result_str = recommend(
            batch_size=3,
            searchspace_json=SEARCHSPACE_JSON,
            objective_json=OBJECTIVE_JSON,
            measurements_json=measurements,
        )
        result = json.loads(result_str)
        assert isinstance(result, list)
        assert len(result) == 3

    def test_recommend_rejects_base64_pickle_measurements(self):
        """base64 (pickle) input is refused, bare or JSON-quoted."""
        df = pd.DataFrame({"x1": [2.0, 4.0], "x2": [10.0, 30.0], "y": [0.3, 0.9]})
        b64 = converter.unstructure(df)
        for measurements in (b64, json.dumps(b64)):
            result = json.loads(
                recommend(
                    batch_size=2,
                    searchspace_json=SEARCHSPACE_JSON,
                    objective_json=OBJECTIVE_JSON,
                    measurements_json=measurements,
                )
            )
            assert "error" in result
            assert "not supported" in result["error"]

    def test_recommend_with_measurements_constructor_dict(self):
        """Constructor-dict measurements are accepted."""
        measurements = {
            "constructor": "from_records",
            "data": [{"x1": 2.0, "x2": 10.0, "y": 0.3}],
        }
        result = json.loads(
            recommend(
                batch_size=2,
                searchspace_json=SEARCHSPACE_JSON,
                objective_json=OBJECTIVE_JSON,
                measurements_json=measurements,
            )
        )
        assert isinstance(result, list)
        assert len(result) == 2

    def test_recommend_rejects_unknown_dataframe_constructor(self):
        """Only allow-listed DataFrame constructors may be invoked."""
        result = json.loads(
            recommend(
                batch_size=1,
                searchspace_json=SEARCHSPACE_JSON,
                objective_json=OBJECTIVE_JSON,
                measurements_json={"constructor": "to_csv", "path_or_buf": "x"},
            )
        )
        assert "error" in result
        assert "Unsupported DataFrame constructor" in result["error"]

    def test_recommend_output_base64(self):
        """Output in base64 format should be a base64-encoded string."""
        result_str = recommend(
            batch_size=1,
            searchspace_json=SEARCHSPACE_JSON,
            objective_json=OBJECTIVE_JSON,
            output_format="base64",
        )
        # base64 output is a JSON string containing a base64-encoded pickle
        result = json.loads(result_str)
        assert isinstance(result, str)
        # Should be deserializable back to a DataFrame
        df = converter.structure(result, pd.DataFrame)
        assert len(df) == 1

    def test_recommend_with_custom_recommender(self):
        """Custom recommender (RandomRecommender) should work."""
        rec_json = json.dumps({"type": "RandomRecommender"})
        result_str = recommend(
            batch_size=2,
            searchspace_json=SEARCHSPACE_JSON,
            objective_json=OBJECTIVE_JSON,
            recommender_json=rec_json,
        )
        result = json.loads(result_str)
        assert isinstance(result, list)
        assert len(result) == 2

    def test_recommend_invalid_searchspace(self):
        """Invalid searchspace should return an error."""
        result_str = recommend(
            batch_size=1,
            searchspace_json='{"type": "SearchSpace", "invalid": true}',
            objective_json=OBJECTIVE_JSON,
        )
        result = json.loads(result_str)
        assert "error" in result


# ---------------------------------------------------------------------------
# predict tool tests
# ---------------------------------------------------------------------------

MEASUREMENTS_JSON = json.dumps(
    [
        {"x1": 1.0, "x2": 10.0, "y": 0.5},
        {"x1": 3.0, "x2": 20.0, "y": 0.8},
        {"x1": 5.0, "x2": 30.0, "y": 0.2},
    ]
)

CANDIDATES_JSON = json.dumps(
    [
        {"x1": 2.0, "x2": 10.0},
        {"x1": 4.0, "x2": 30.0},
    ]
)


class TestPredict:
    def test_predict_mean_std(self):
        """Default stats should yield mean and std columns per target."""
        result_str = predict(
            searchspace_json=SEARCHSPACE_JSON,
            objective_json=OBJECTIVE_JSON,
            candidates_json=CANDIDATES_JSON,
            measurements_json=MEASUREMENTS_JSON,
        )
        result = json.loads(result_str)
        assert isinstance(result, list)
        assert len(result) == 2
        assert "y_mean" in result[0]
        assert "y_std" in result[0]

    def test_predict_with_quantiles(self):
        """Float stats should be computed as quantile columns."""
        result_str = predict(
            searchspace_json=SEARCHSPACE_JSON,
            objective_json=OBJECTIVE_JSON,
            candidates_json=CANDIDATES_JSON,
            measurements_json=MEASUREMENTS_JSON,
            stats=["mean", 0.05, 0.95],
        )
        result = json.loads(result_str)
        assert isinstance(result, list)
        assert "y_mean" in result[0]
        assert "y_Q_0.05" in result[0]
        assert "y_Q_0.95" in result[0]

    def test_predict_requires_measurements(self):
        """Empty measurements should return an error."""
        result_str = predict(
            searchspace_json=SEARCHSPACE_JSON,
            objective_json=OBJECTIVE_JSON,
            candidates_json=CANDIDATES_JSON,
            measurements_json="[]",
        )
        result = json.loads(result_str)
        assert "error" in result

    def test_predict_output_base64(self):
        """Output in base64 format should round-trip to a DataFrame."""
        result_str = predict(
            searchspace_json=SEARCHSPACE_JSON,
            objective_json=OBJECTIVE_JSON,
            candidates_json=CANDIDATES_JSON,
            measurements_json=MEASUREMENTS_JSON,
            output_format="base64",
        )
        result = json.loads(result_str)
        assert isinstance(result, str)
        df = converter.structure(result, pd.DataFrame)
        assert len(df) == 2

    def test_predict_custom_surrogate(self):
        """A custom surrogate type should be accepted."""
        result_str = predict(
            searchspace_json=SEARCHSPACE_JSON,
            objective_json=OBJECTIVE_JSON,
            candidates_json=CANDIDATES_JSON,
            measurements_json=MEASUREMENTS_JSON,
            surrogate_json=json.dumps({"type": "RandomForestSurrogate"}),
        )
        result = json.loads(result_str)
        assert isinstance(result, list)
        assert len(result) == 2
        assert "y_mean" in result[0]

    def test_predict_unknown_surrogate(self):
        """An unknown surrogate type should return an error."""
        result_str = predict(
            searchspace_json=SEARCHSPACE_JSON,
            objective_json=OBJECTIVE_JSON,
            candidates_json=CANDIDATES_JSON,
            measurements_json=MEASUREMENTS_JSON,
            surrogate_json=json.dumps({"type": "NonExistentSurrogate"}),
        )
        result = json.loads(result_str)
        assert "error" in result
        assert "Unknown surrogate type" in result["error"]


# ---------------------------------------------------------------------------
# predict tool: multi-target objectives
#
# A single-output surrogate (the default) cannot model an objective that needs
# multiple models. These tests verify the tool replicates the surrogate per
# target so the output shape is correct regardless of the target/stat counts.
# ---------------------------------------------------------------------------

from baybe.objectives.desirability import DesirabilityObjective  # noqa: E402
from baybe.objectives.pareto import ParetoObjective  # noqa: E402

MULTI_MEASUREMENTS_JSON = json.dumps(
    [
        {"x1": 1.0, "x2": 10.0, "y1": 0.5, "y2": 0.4},
        {"x1": 3.0, "x2": 20.0, "y1": 0.8, "y2": 0.6},
        {"x1": 5.0, "x2": 30.0, "y1": 0.2, "y2": 0.9},
    ]
)


def _desirability_objective_json() -> str:
    """A 2-target desirability objective that requires two surrogate models."""
    t1 = NumericalTarget.normalized_ramp("y1", cutoffs=(0, 1))
    t2 = NumericalTarget.normalized_ramp("y2", cutoffs=(0, 1))
    return DesirabilityObjective([t1, t2], as_pre_transformation=False).to_json()


def _pareto_objective_json() -> str:
    """A 2-target Pareto objective (a genuine multi-output objective)."""
    t1 = NumericalTarget("y1", minimize=False)
    t2 = NumericalTarget("y2", minimize=False)
    return ParetoObjective([t1, t2]).to_json()


def test_predict_desirability_multi_target():
    """Desirability (as_pre_transformation=False) yields per-target columns."""
    result_str = predict(
        searchspace_json=SEARCHSPACE_JSON,
        objective_json=_desirability_objective_json(),
        candidates_json=CANDIDATES_JSON,
        measurements_json=MULTI_MEASUREMENTS_JSON,
    )
    result = json.loads(result_str)
    assert isinstance(result, list)
    assert len(result) == 2
    assert set(result[0]) == {"y1_mean", "y1_std", "y2_mean", "y2_std"}


def test_predict_desirability_multi_target_quantiles():
    """Shaping stays correct with a different stat set (quantiles)."""
    result_str = predict(
        searchspace_json=SEARCHSPACE_JSON,
        objective_json=_desirability_objective_json(),
        candidates_json=CANDIDATES_JSON,
        measurements_json=MULTI_MEASUREMENTS_JSON,
        stats=["mean", 0.05],
    )
    result = json.loads(result_str)
    assert isinstance(result, list)
    assert len(result) == 2
    assert set(result[0]) == {"y1_mean", "y1_Q_0.05", "y2_mean", "y2_Q_0.05"}


def test_predict_pareto_multi_target():
    """Pareto objectives (multi-output) yield per-target columns."""
    result_str = predict(
        searchspace_json=SEARCHSPACE_JSON,
        objective_json=_pareto_objective_json(),
        candidates_json=CANDIDATES_JSON,
        measurements_json=MULTI_MEASUREMENTS_JSON,
    )
    result = json.loads(result_str)
    assert isinstance(result, list)
    assert len(result) == 2
    assert set(result[0]) == {"y1_mean", "y1_std", "y2_mean", "y2_std"}


def test_predict_single_target_unaffected():
    """Single-target objectives are not replicated and keep single columns."""
    measurements = json.dumps(
        [
            {"x1": 1.0, "x2": 10.0, "y": 0.5},
            {"x1": 3.0, "x2": 20.0, "y": 0.8},
            {"x1": 5.0, "x2": 30.0, "y": 0.2},
        ]
    )
    result_str = predict(
        searchspace_json=SEARCHSPACE_JSON,
        objective_json=OBJECTIVE_JSON,
        candidates_json=CANDIDATES_JSON,
        measurements_json=measurements,
    )
    result = json.loads(result_str)
    assert isinstance(result, list)
    assert len(result) == 2
    assert set(result[0]) == {"y_mean", "y_std"}


def test_prepare_surrogate_replicates_single_output():
    """A single-output surrogate is replicated for a multi-model objective."""
    from baybe.objectives.base import Objective
    from baybe.surrogates.composite import CompositeSurrogate
    from baybe.surrogates.gaussian_process import GaussianProcessSurrogate

    from baybe_mcp.server import _prepare_surrogate

    objective = converter.structure(json.loads(_pareto_objective_json()), Objective)
    surrogate = GaussianProcessSurrogate()
    prepared = _prepare_surrogate(surrogate, objective)
    assert isinstance(prepared, CompositeSurrogate)


def test_prepare_surrogate_passthrough_already_replicated():
    """An already-replicated surrogate is left untouched, not re-replicated."""
    from baybe.objectives.base import Objective
    from baybe.surrogates.gaussian_process import GaussianProcessSurrogate

    from baybe_mcp.server import _prepare_surrogate

    objective = converter.structure(json.loads(_pareto_objective_json()), Objective)
    replicated = GaussianProcessSurrogate().replicate()
    prepared = _prepare_surrogate(replicated, objective)
    # Same object: the guard must not replicate a surrogate that already handles
    # multiple targets (a CompositeSurrogate has no `replicate` method).
    assert prepared is replicated


# ---------------------------------------------------------------------------
# parameter_importance tool tests
# ---------------------------------------------------------------------------

from baybe_mcp.server import parameter_importance  # noqa: E402

# A few extra points make the SHAP explanation well-defined.
IMPORTANCE_MEASUREMENTS_JSON = json.dumps(
    [
        {"x1": 1.0, "x2": 10.0, "y": 0.5},
        {"x1": 3.0, "x2": 20.0, "y": 0.8},
        {"x1": 5.0, "x2": 30.0, "y": 0.2},
        {"x1": 2.0, "x2": 10.0, "y": 0.4},
        {"x1": 4.0, "x2": 30.0, "y": 0.9},
    ]
)
IMPORTANCE_MULTI_MEASUREMENTS_JSON = json.dumps(
    [
        {"x1": 1.0, "x2": 10.0, "y1": 0.5, "y2": 0.4},
        {"x1": 3.0, "x2": 20.0, "y1": 0.8, "y2": 0.6},
        {"x1": 5.0, "x2": 30.0, "y1": 0.2, "y2": 0.9},
        {"x1": 2.0, "x2": 10.0, "y1": 0.4, "y2": 0.5},
        {"x1": 4.0, "x2": 30.0, "y1": 0.9, "y2": 0.1},
    ]
)


def test_parameter_importance_single_target():
    """One importance value per parameter for a single-target objective."""
    pytest.importorskip("shap")
    result_str = parameter_importance(
        searchspace_json=SEARCHSPACE_JSON,
        objective_json=OBJECTIVE_JSON,
        measurements_json=IMPORTANCE_MEASUREMENTS_JSON,
    )
    result = json.loads(result_str)
    assert isinstance(result, list)
    assert {r["parameter"] for r in result} == {"x1", "x2"}
    assert all(set(r) == {"parameter", "y_importance"} for r in result)


def test_parameter_importance_multi_target():
    """One importance column per target for a multi-target objective."""
    pytest.importorskip("shap")
    result_str = parameter_importance(
        searchspace_json=SEARCHSPACE_JSON,
        objective_json=_pareto_objective_json(),
        measurements_json=IMPORTANCE_MULTI_MEASUREMENTS_JSON,
    )
    result = json.loads(result_str)
    assert isinstance(result, list)
    assert {r["parameter"] for r in result} == {"x1", "x2"}
    assert all(
        set(r) == {"parameter", "y1_importance", "y2_importance"} for r in result
    )


def test_parameter_importance_use_comp_rep():
    """Computational representation is explained when requested."""
    pytest.importorskip("shap")
    result_str = parameter_importance(
        searchspace_json=SEARCHSPACE_JSON,
        objective_json=OBJECTIVE_JSON,
        measurements_json=IMPORTANCE_MEASUREMENTS_JSON,
        use_comp_rep=True,
    )
    result = json.loads(result_str)
    assert isinstance(result, list)
    assert len(result) >= 1
    assert all("parameter" in r and "y_importance" in r for r in result)


def test_parameter_importance_requires_measurements():
    """Empty measurements should return an error."""
    result_str = parameter_importance(
        searchspace_json=SEARCHSPACE_JSON,
        objective_json=OBJECTIVE_JSON,
        measurements_json="[]",
    )
    result = json.loads(result_str)
    assert "error" in result


def test_parameter_importance_unknown_surrogate():
    """An unknown surrogate type should return an error."""
    result_str = parameter_importance(
        searchspace_json=SEARCHSPACE_JSON,
        objective_json=OBJECTIVE_JSON,
        measurements_json=IMPORTANCE_MEASUREMENTS_JSON,
        surrogate_json=json.dumps({"type": "NonExistentSurrogate"}),
    )
    result = json.loads(result_str)
    assert "error" in result
    assert "Unknown surrogate type" in result["error"]


def test_parameter_importance_description_lists_explainers():
    """The tool description lists all valid explainers for the loaded version."""
    from baybe.insights.shap import NON_SHAP_EXPLAINERS, SHAP_EXPLAINERS

    from baybe_mcp.server import _PARAMETER_IMPORTANCE_DESCRIPTION

    description = _PARAMETER_IMPORTANCE_DESCRIPTION
    for name in SHAP_EXPLAINERS | NON_SHAP_EXPLAINERS:
        assert name in description
    assert "KernelExplainer" in description
    assert "use_comp_rep" in description


def test_schema_shapinsight_valid_explainers():
    """The SHAPInsight schema exposes the valid explainer names."""
    from baybe.insights.shap import EXPLAINERS

    from baybe_mcp.introspect import build_schema

    schema = build_schema("SHAPInsight")
    assert schema["valid_explainers"] == sorted(EXPLAINERS)
