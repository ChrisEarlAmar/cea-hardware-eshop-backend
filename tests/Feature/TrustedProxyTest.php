<?php

namespace Tests\Feature;

use Illuminate\Http\Request;
use Illuminate\Support\Facades\Route;
use Tests\TestCase;

class TrustedProxyTest extends TestCase
{
    protected function setUp(): void
    {
        parent::setUp();

        Route::get('/_probe', fn (Request $request) => [
            'ip' => $request->ip(),
            'secure' => $request->secure(),
            'host' => $request->getHost(),
        ]);
    }

    public function test_forwarded_headers_from_the_private_gateway_are_honoured(): void
    {
        $response = $this->withServerVariables(['REMOTE_ADDR' => '172.18.0.5'])
            ->withHeaders([
                'X-Forwarded-For' => '198.51.100.7',
                'X-Forwarded-Proto' => 'https',
                'X-Forwarded-Host' => 'shop.example.org',
            ])
            ->getJson('/_probe')
            ->assertOk();

        $response->assertJson(['ip' => '198.51.100.7', 'secure' => true, 'host' => 'shop.example.org']);
        $response->assertHeader('Strict-Transport-Security');
    }

    public function test_a_client_cannot_spoof_its_address_by_sending_forwarded_headers_directly(): void
    {
        $this->withServerVariables(['REMOTE_ADDR' => '203.0.113.9'])
            ->withHeaders(['X-Forwarded-For' => '198.51.100.7', 'X-Forwarded-Proto' => 'https'])
            ->getJson('/_probe')
            ->assertOk()
            ->assertJson(['ip' => '203.0.113.9', 'secure' => false]);
    }

    public function test_a_spoofed_leftmost_forwarded_address_is_ignored_when_the_gateway_appends_the_real_one(): void
    {
        $this->withServerVariables(['REMOTE_ADDR' => '172.18.0.5'])
            ->withHeaders(['X-Forwarded-For' => '10.9.9.9, 198.51.100.7'])
            ->getJson('/_probe')
            ->assertOk()
            ->assertJson(['ip' => '198.51.100.7']);
    }
}
