import { requestNotification } from "./notificationTransport";

export async function sendWelcomeEmail(
  user: { id: string; email: string; fullName: string }
): Promise<void> {
  await requestNotification({
    userId: user.id,
    channel: "EMAIL",
    title: "Welcome to Jhanvi Cars",
    message: `Hello ${user.fullName}, welcome to Jhanvi Cars! Your account has been created successfully.`,
    recipient: user.email,
    idempotencyKey: `user:${user.id}:WELCOME`
  });
}
