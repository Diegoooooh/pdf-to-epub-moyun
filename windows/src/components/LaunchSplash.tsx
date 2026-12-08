import React, { useEffect, useState } from "react";

export const LaunchSplash: React.FC = () => {
  const [visible, setVisible] = useState(true);
  const [dissolving, setDissolving] = useState(false);

  useEffect(() => {
    const t1 = setTimeout(() => setDissolving(true), 460);
    const t2 = setTimeout(() => setVisible(false), 1120);
    return () => {
      clearTimeout(t1);
      clearTimeout(t2);
    };
  }, []);

  if (!visible) return null;

  return (
    <div className={`splash-overlay ${dissolving ? "dissolving" : ""}`}>
      <div className={`splash-logo-wrap ${dissolving ? "dissolving" : ""}`}>
        <img className="splash-logo" src="/assets/logo-light.png" alt="墨韵EPUB" />
        <div className="splash-title">墨韵EPUB</div>
      </div>
    </div>
  );
};
