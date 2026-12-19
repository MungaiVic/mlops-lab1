from opentelemetry import trace
from opentelemetry.exporter.otlp.proto.http.trace_exporter import OTLPSpanExporter
from opentelemetry.sdk.resources import Resource
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import BatchSpanProcessor

provider = TracerProvider(resource=Resource.create({"service.name": "model-serving-demo"}))
provider.add_span_processor(
    BatchSpanProcessor(OTLPSpanExporter(endpoint="http://localhost:4318/v1/traces"))
)
trace.set_tracer_provider(provider)
tracer = trace.get_tracer("demo")

with tracer.start_as_current_span("predict") as span:
    span.set_attribute("model.name", "fraud-toy-model")
    span.set_attribute("customer.phone", "0712345678")   # FAKE, planted for Step 3
    span.set_attribute("note", "customer asked to call back on 0712345678")   # FAKE number

provider.shutdown()   # flushes the batch before the script exits
# provider.force_flush()
