import random
import time

from opentelemetry import metrics
from opentelemetry.exporter.otlp.proto.http.metric_exporter import OTLPMetricExporter
from opentelemetry.sdk.metrics import MeterProvider
from opentelemetry.sdk.metrics.export import PeriodicExportingMetricReader
from opentelemetry.sdk.resources import Resource

resource = Resource.create({"service.name": "model-serving-demo"})
reader = PeriodicExportingMetricReader(
    OTLPMetricExporter(endpoint="http://localhost:4318/v1/metrics"),
    export_interval_millis=5000,
)
provider = MeterProvider(resource=resource, metric_readers=[reader])
metrics.set_meter_provider(provider)
meter = metrics.get_meter("demo")

predictions = meter.create_counter("predictions", unit="1", description="Predictions served")
latency = meter.create_histogram("prediction_latency", unit="s", description="Prediction latency")

try:
    for _ in range(120):                       # about 2 minutes of traffic
        outcome = "ok" if random.random() > 0.1 else "error"
        start = time.perf_counter()
        time.sleep(random.uniform(0.01, 0.2))  # pretend to do work
        latency.record(time.perf_counter() - start, {"model": "fraud-toy-model"})
        predictions.add(1, {"model": "fraud-toy-model", "outcome": outcome})
        time.sleep(1)
finally:
    provider.shutdown()                        # flush the last interval
