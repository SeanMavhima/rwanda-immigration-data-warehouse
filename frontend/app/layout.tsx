import type { Metadata } from "next";
import "./globals.css";

export const metadata: Metadata = {
  title: "RIDWIP: Immigration Data Warehouse prototype",
  description: "Development prototype using synthetic data only. Not an official DGIE system.",
  robots: { index: false, follow: false },
};

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="en">
      <body>{children}</body>
    </html>
  );
}
