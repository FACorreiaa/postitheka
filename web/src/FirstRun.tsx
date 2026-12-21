import type { PlatformInfo } from "./api";
import mascot from "./assets/mascot-256.webp";
import { ConnectOptions } from "./Connect";
import "./FirstRun.css";

interface Props {
  platforms: PlatformInfo[];
  onConnected: () => Promise<void>;
  onSkip: () => void;
}

/** In place of the composer while a person has no destination (ONB-001). It leaves by itself
 * when the first account is connected: the workspace derives it from the accounts list. */
export default function FirstRun({ platforms, onConnected, onSkip }: Props) {
  return (
    <main className="first-run" aria-labelledby="first-run-h">
      <img src={mascot} alt="" width={285} height={256} />
      <h1 id="first-run-h">Where should your posts go?</h1>
      <p className="lede">Connect a destination to start writing.</p>
      <div className="first-run-options">
        <ConnectOptions platforms={platforms} onConnected={onConnected} />
      </div>
      <button className="quiet" onClick={onSkip}>
        Skip for now
      </button>
    </main>
  );
}
