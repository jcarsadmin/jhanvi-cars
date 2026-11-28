import { Kafka, Partitioners, Producer, logLevel } from "kafkajs";

/**
 * How this service asks notification-service to send something.
 *
 *   NOTIFICATIONS_TRANSPORT=kafka  publish to the Kafka topic (default in the Helm chart).
 *                                  notification-service consumes it, so a notification
 *                                  outage no longer loses emails: they wait in Kafka.
 *   NOTIFICATIONS_TRANSPORT=http   POST /notifications directly (local dev without Kafka).
 *
 * Kafka settings:
 *   KAFKA_BROKERS                 comma-separated, e.g. jhanvi-kafka-kafka-bootstrap.kafka:9092
 *   KAFKA_NOTIFICATIONS_TOPIC     default "notification-requests"
 *   KAFKA_CLIENT_ID               default: SERVICE_NAME or "jhanvi-cars"
 *
 * The message key is the idempotencyKey (or userId), so retries of the same notification
 * land on the same partition, and notification-service drops duplicates by that key.
 */
export interface NotificationRequest {
  userId: string;
  bookingId?: string | null;
  channel: "EMAIL" | "SMS" | "PUSH";
  title: string;
  message: string;
  recipient: string;
  idempotencyKey?: string;
}

const transport = (): string =>
  (process.env.NOTIFICATIONS_TRANSPORT ?? "http").toLowerCase();

const topic = (): string =>
  process.env.KAFKA_NOTIFICATIONS_TOPIC ?? "notification-requests";

let producerPromise: Promise<Producer> | null = null;

function getProducer(): Promise<Producer> {
  if (!producerPromise) {
    const brokers = (process.env.KAFKA_BROKERS ?? "")
      .split(",")
      .map((b) => b.trim())
      .filter(Boolean);

    if (brokers.length === 0) {
      throw new Error("KAFKA_BROKERS is not set (NOTIFICATIONS_TRANSPORT=kafka)");
    }

    const kafka = new Kafka({
      clientId: process.env.KAFKA_CLIENT_ID ?? process.env.SERVICE_NAME ?? "jhanvi-cars",
      brokers,
      logLevel: logLevel.WARN,
      retry: { retries: 5 }
    });

    const producer = kafka.producer({
      idempotent: true, // exactly-once per partition on the producer side; requires acks=all
      maxInFlightRequests: 1,
      createPartitioner: Partitioners.DefaultPartitioner
    });

    producerPromise = producer.connect().then(() => producer);
    producerPromise.catch(() => {
      producerPromise = null; // try again on the next send
    });
  }
  return producerPromise;
}

async function publishToKafka(request: NotificationRequest): Promise<void> {
  const producer = await getProducer();
  await producer.send({
    topic: topic(),
    acks: -1,
    messages: [
      {
        key: request.idempotencyKey ?? request.userId,
        value: JSON.stringify(request),
        headers: { "content-type": "application/json", "schema-version": "1" }
      }
    ]
  });
}

async function postToNotificationService(request: NotificationRequest): Promise<void> {
  const token = process.env.INTERNAL_SERVICE_TOKEN;
  if (!token) {
    throw new Error("INTERNAL_SERVICE_TOKEN is missing");
  }

  const baseUrl = process.env.NOTIFICATION_SERVICE_URL ?? "http://localhost:3007";
  const response = await fetch(`${baseUrl}/notifications`, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "x-internal-service-token": token
    },
    body: JSON.stringify(request)
  });

  if (!response.ok) {
    throw new Error(`Notification Service returned ${response.status}`);
  }
}

export async function requestNotification(request: NotificationRequest): Promise<void> {
  if (transport() === "kafka") {
    return publishToKafka(request);
  }
  return postToNotificationService(request);
}

export async function closeNotificationTransport(): Promise<void> {
  if (producerPromise) {
    const producer = await producerPromise.catch(() => null);
    producerPromise = null;
    await producer?.disconnect().catch(() => undefined);
  }
}
