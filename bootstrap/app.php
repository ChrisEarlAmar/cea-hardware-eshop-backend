<?php

use App\Http\Middleware\EnsureUserIsStaff;
use App\Http\Middleware\RequestId;
use App\Http\Middleware\SecurityHeaders;
use App\Support\ApiResponse;
use Illuminate\Auth\AuthenticationException;
use Illuminate\Auth\Access\AuthorizationException;
use Illuminate\Database\Eloquent\ModelNotFoundException;
use Illuminate\Foundation\Application;
use Illuminate\Foundation\Configuration\Exceptions;
use Illuminate\Foundation\Configuration\Middleware;
use Illuminate\Http\Request;
use Illuminate\Validation\ValidationException;
use Symfony\Component\HttpKernel\Exception\AccessDeniedHttpException;
use Symfony\Component\HttpKernel\Exception\HttpExceptionInterface;
use Symfony\Component\HttpKernel\Exception\NotFoundHttpException;

return Application::configure(basePath: dirname(__DIR__))
    ->withRouting(
        web: __DIR__.'/../routes/web.php',
        api: __DIR__.'/../routes/api.php',
        commands: __DIR__.'/../routes/console.php',
        health: '/up',
    )
    ->withMiddleware(function (Middleware $middleware): void {
        // Laravel's default 60-requests/minute-per-user-or-IP limiter,
        // applied to every api/* route via the "api" middleware group.
        $middleware->throttleApi();

        // Laravel sits behind the Nginx gateway (and, later, possibly a TLS
        // terminator), so REMOTE_ADDR is the proxy, not the client. Trusting
        // the proxy's forwarded headers is what makes $request->ip() (rate
        // limiting, login lockout), $request->secure() (HSTS) and generated
        // URLs reflect the real request. Only private/loopback ranges are
        // trusted by default: the API container is never published, so the
        // only peers it sees are other containers. Override with a
        // comma-separated TRUSTED_PROXIES list, or '*' only if you are sure
        // nothing untrusted can reach the app directly.
        $middleware->trustProxies(
            at: array_values(array_filter(array_map('trim', explode(',', (string) env(
                'TRUSTED_PROXIES',
                '127.0.0.1,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16',
            ))))),
            headers: Request::HEADER_X_FORWARDED_FOR
                | Request::HEADER_X_FORWARDED_HOST
                | Request::HEADER_X_FORWARDED_PORT
                | Request::HEADER_X_FORWARDED_PROTO,
        );

        $middleware->prepend(RequestId::class);
        $middleware->append(SecurityHeaders::class);

        $middleware->alias(['staff' => EnsureUserIsStaff::class]);
    })
    ->withExceptions(function (Exceptions $exceptions): void {
        // Every API response - success or error - follows one consistent
        // envelope. This renderer is the single place that decides the
        // error shape for API requests; non-API requests fall through to
        // Laravel's normal rendering.
        $exceptions->render(function (\Throwable $e, $request) {
            if (! $request->is('api/*')) {
                return null;
            }

            if ($e instanceof ValidationException) {
                return ApiResponse::error('validation_failed', $e->getMessage(), 422, $e->errors());
            }

            if ($e instanceof AuthenticationException) {
                return ApiResponse::error(
                    'unauthenticated',
                    'Authentication is required to access this resource.',
                    401,
                );
            }

            if ($e instanceof AuthorizationException || $e instanceof AccessDeniedHttpException) {
                // Laravel converts AuthorizationException into
                // AccessDeniedHttpException before it reaches this renderer,
                // so both need to be checked here.
                return ApiResponse::error(
                    'forbidden',
                    $e->getMessage() ?: 'You are not authorized to perform this action.',
                    403,
                );
            }

            if ($e instanceof ModelNotFoundException || $e instanceof NotFoundHttpException) {
                return ApiResponse::error('not_found', 'The requested resource was not found.', 404);
            }

            if ($e instanceof HttpExceptionInterface) {
                return ApiResponse::error(
                    'http_error',
                    $e->getMessage() ?: 'An error occurred.',
                    $e->getStatusCode(),
                );
            }

            report($e);

            return ApiResponse::error(
                'server_error',
                'Something went wrong. Please try again later.',
                500,
            );
        });
    })->create();
