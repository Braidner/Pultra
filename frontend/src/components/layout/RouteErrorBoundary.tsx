import { Component, lazy, type ComponentType, type ReactNode } from "react";
import { useLocation } from "react-router-dom";
import { Button } from "../ui/button.tsx";

const RETRY_KEY = "pultra-route-load-retry";

class RouteLoadError extends Error {}

export function lazyRoute<RouteComponent extends ComponentType<any>>(
  load: () => Promise<{ default: RouteComponent }>,
) {
  return lazy(async () => {
    let route;
    try {
      route = await load();
    } catch (cause) {
      throw new RouteLoadError("Could not load the application route", { cause });
    }

    try {
      window.sessionStorage.removeItem(RETRY_KEY);
    } catch {
      // Storage can be unavailable in restricted browsing contexts.
    }
    return route;
  });
}

type BoundaryProps = { pathname: string; children: ReactNode };
type BoundaryState = { pathname: string; failed: boolean };

class RouteBoundary extends Component<BoundaryProps, BoundaryState> {
  state: BoundaryState = { pathname: this.props.pathname, failed: false };

  static getDerivedStateFromProps(props: BoundaryProps, state: BoundaryState) {
    return props.pathname === state.pathname ? null : { pathname: props.pathname, failed: false };
  }

  static getDerivedStateFromError() {
    return { failed: true };
  }

  componentDidCatch(error: Error) {
    if (!(error instanceof RouteLoadError)) return;
    try {
      if (window.sessionStorage.getItem(RETRY_KEY) === this.props.pathname) return;
      window.sessionStorage.setItem(RETRY_KEY, this.props.pathname);
    } catch {
      return;
    }
    // A dynamic import can keep failing in this document's module map after a deploy.
    window.location.reload();
  }

  render() {
    if (!this.state.failed) return this.props.children;
    return (
      <div role="alert" className="flex flex-col items-start gap-3 px-4 py-6 sm:px-6">
        <p className="text-ink">Не удалось открыть раздел.</p>
        <Button onClick={() => window.location.reload()}>Обновить страницу</Button>
      </div>
    );
  }
}

export function RouteErrorBoundary({ children }: { children: ReactNode }) {
  const { pathname } = useLocation();
  return <RouteBoundary pathname={pathname}>{children}</RouteBoundary>;
}
