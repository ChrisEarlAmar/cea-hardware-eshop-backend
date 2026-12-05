<?php

namespace Tests\Feature;

use Illuminate\Foundation\Testing\RefreshDatabase;
use Tests\TestCase;

class ApiRateLimitTest extends TestCase
{
    use RefreshDatabase;

    /** A request as the Next.js container makes it for one visitor, through the private gateway. */
    private function asVisitor(string $clientIp): static
    {
        return $this->withServerVariables(['REMOTE_ADDR' => '172.18.0.5'])
            ->withHeaders(['X-Forwarded-For' => $clientIp]);
    }

    public function test_the_limit_comes_from_configuration(): void
    {
        config(['app.api_rate_limit_per_minute' => 2]);

        $this->asVisitor('198.51.100.7')->getJson('/api/categories')->assertOk();
        $this->asVisitor('198.51.100.7')->getJson('/api/categories')->assertOk();
        $this->asVisitor('198.51.100.7')->getJson('/api/categories')->assertStatus(429);
    }

    public function test_visitors_behind_the_frontend_do_not_share_one_bucket(): void
    {
        config(['app.api_rate_limit_per_minute' => 1]);

        $this->asVisitor('198.51.100.7')->getJson('/api/categories')->assertOk();
        $this->asVisitor('198.51.100.7')->getJson('/api/categories')->assertStatus(429);

        // A different visitor is unaffected by the first one's exhausted limit.
        $this->asVisitor('198.51.100.8')->getJson('/api/categories')->assertOk();
    }

    public function test_the_default_limit_is_unchanged(): void
    {
        $this->assertSame(60, config('app.api_rate_limit_per_minute'));
    }
}
