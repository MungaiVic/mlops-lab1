import mlflow
from mlflow import MlflowClient
from mlflow.models import infer_signature
from mlflow.sklearn import log_model as log_sklearn_model
from sklearn.datasets import make_classification
from sklearn.ensemble import RandomForestClassifier
from sklearn.metrics import accuracy_score, f1_score
from sklearn.model_selection import train_test_split

MODEL_NAME = "fraud-toy-model"

TRACKING_URI = "http://localhost:5001"
mlflow.set_tracking_uri(TRACKING_URI)

actual = mlflow.get_tracking_uri()
print("tracking:", repr(actual))
assert actual == TRACKING_URI, f"expected {TRACKING_URI}, got {actual!r}"

mlflow.set_experiment("fraud-toy")

X, y = make_classification(
    n_samples=2000, n_features=12, n_informative=6,
    weights=[0.95, 0.05], random_state=42,
)
X_train, X_test, y_train, y_test = train_test_split(
    X, y, test_size=0.2, stratify=y, random_state=42
)

for n_estimators in (50, 100, 200):
    with mlflow.start_run(run_name=f"rf-{n_estimators}"):
        max_depth = 6
        seed = 42

        model = RandomForestClassifier(
            n_estimators=n_estimators,
            max_depth=max_depth,
            random_state=seed,
        ).fit(X_train, y_train)
        preds = model.predict(X_test)

        mlflow.log_params(
                    {"n_estimators": n_estimators, "max_depth": max_depth, "random_state": seed}
                )
        mlflow.log_metric("f1", f1_score(y_test, preds))
        mlflow.log_metric("accuracy", accuracy_score(y_test, preds))
        log_sklearn_model(
            model,
            name="model",
            signature=infer_signature(X_test, preds),
            registered_model_name=MODEL_NAME,
            skops_trusted_types=["sklearn.tree._tree.Tree"],
        )

client=MlflowClient()
latest = max(client.search_model_versions(f"name='{MODEL_NAME}'"),
    key=lambda v:int(v.version))
client.set_registered_model_alias(MODEL_NAME, "champion", latest.version)
print(f"alias 'champion' -> version {latest.version}")
