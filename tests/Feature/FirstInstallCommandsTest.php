<?php

namespace Tests\Feature;

use App\Models\Category;
use App\Models\Order;
use App\Models\Product;
use App\Models\ProductImage;
use App\Models\User;
use Database\Seeders\DatabaseSeeder;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Http;
use Illuminate\Support\Facades\Storage;
use Tests\TestCase;

class FirstInstallCommandsTest extends TestCase
{
    use RefreshDatabase;

    protected function tearDown(): void
    {
        putenv('STAFF_PASSWORD');
        putenv('ALLOW_DEMO_SEED');
        putenv('DEMO_USER_PASSWORD');
        putenv('DEMO_STAFF_PASSWORD');
        unset($_ENV['STAFF_PASSWORD'], $_SERVER['STAFF_PASSWORD'], $_ENV['ALLOW_DEMO_SEED'], $_SERVER['ALLOW_DEMO_SEED']);

        parent::tearDown();
    }

    public function test_seed_catalog_installs_the_catalog_without_touching_accounts(): void
    {
        Storage::fake('public');
        Http::fake(['placehold.co/*' => Http::response('png-bytes', 200)]);

        $this->artisan('eshop:seed-catalog')->assertSuccessful();

        $this->assertGreaterThan(0, Category::count());
        $this->assertGreaterThan(0, Product::count());
        $this->assertSame(0, User::count(), 'catalog seeding must not create any accounts');
        $this->assertNotNull(Product::first()->image_url);
    }

    public function test_seed_catalog_is_a_no_op_on_an_existing_catalog(): void
    {
        Storage::fake('public');
        Http::fake(['placehold.co/*' => Http::response('png-bytes', 200)]);

        $this->artisan('eshop:seed-catalog')->assertSuccessful();
        $products = Product::count();
        $user = User::factory()->create(['email' => 'customer@example.org']);

        $this->artisan('eshop:seed-catalog')
            ->expectsOutputToContain('Catalog already present')
            ->assertSuccessful();

        $this->assertSame($products, Product::count());
        $this->assertTrue(User::whereKey($user->id)->exists(), 'existing customers must survive a repeated install');
    }

    public function test_seed_catalog_survives_failed_image_downloads_and_says_so(): void
    {
        Storage::fake('public');
        Http::fake(['placehold.co/*' => Http::response('nope', 500)]);

        $this->artisan('eshop:seed-catalog')
            ->expectsOutputToContain('have no image')
            ->assertSuccessful();

        $this->assertGreaterThan(0, Product::count());
        $this->assertSame(0, ProductImage::count());
    }

    public function test_create_staff_creates_a_staff_account_from_the_environment_password(): void
    {
        putenv('STAFF_PASSWORD=a-long-sandbox-password');
        $_ENV['STAFF_PASSWORD'] = $_SERVER['STAFF_PASSWORD'] = 'a-long-sandbox-password';

        $this->artisan('eshop:create-staff', ['email' => 'Owner@Example.org', 'name' => 'Shop Owner'])
            ->doesntExpectOutputToContain('a-long-sandbox-password')
            ->assertSuccessful();

        $user = User::where('email', 'owner@example.org')->firstOrFail();
        $this->assertTrue($user->is_staff);
        $this->assertTrue(\Illuminate\Support\Facades\Hash::check('a-long-sandbox-password', $user->password));
    }

    public function test_create_staff_never_modifies_an_existing_account(): void
    {
        $existing = User::factory()->create(['email' => 'taken@example.org', 'is_staff' => false]);
        putenv('STAFF_PASSWORD=a-long-sandbox-password');
        $_ENV['STAFF_PASSWORD'] = $_SERVER['STAFF_PASSWORD'] = 'a-long-sandbox-password';

        $this->artisan('eshop:create-staff', ['email' => 'taken@example.org', 'name' => 'Someone'])->assertFailed();

        $this->assertFalse($existing->fresh()->is_staff);
    }

    public function test_create_staff_rejects_short_passwords_and_missing_passwords(): void
    {
        putenv('STAFF_PASSWORD=short');
        $_ENV['STAFF_PASSWORD'] = $_SERVER['STAFF_PASSWORD'] = 'short';
        $this->artisan('eshop:create-staff', ['email' => 'a@example.org', 'name' => 'A'])->assertFailed();

        putenv('STAFF_PASSWORD');
        unset($_ENV['STAFF_PASSWORD'], $_SERVER['STAFF_PASSWORD']);
        $this->artisan('eshop:create-staff', ['email' => 'a@example.org', 'name' => 'A', '--no-interaction' => true])
            ->expectsOutputToContain('No password supplied')
            ->assertFailed();

        $this->assertSame(0, User::count());
    }

    public function test_create_staff_prompts_for_a_hidden_password_when_none_is_in_the_environment(): void
    {
        $this->artisan('eshop:create-staff', ['email' => 'prompt@example.org', 'name' => 'Prompted'])
            ->expectsQuestion('Password (input is hidden)', 'typed-at-the-prompt-1')
            ->expectsQuestion('Repeat the password', 'typed-at-the-prompt-1')
            ->assertSuccessful();

        $this->assertTrue(User::where('email', 'prompt@example.org')->firstOrFail()->is_staff);

        $this->artisan('eshop:create-staff', ['email' => 'mismatch@example.org', 'name' => 'Mismatch'])
            ->expectsQuestion('Password (input is hidden)', 'typed-at-the-prompt-1')
            ->expectsQuestion('Repeat the password', 'a-different-password')
            ->assertFailed();

        $this->assertFalse(User::where('email', 'mismatch@example.org')->exists());
    }

    public function test_demo_seeder_refuses_to_run_in_production_without_explicit_opt_in(): void
    {
        $this->app['env'] = 'production';
        putenv('DEMO_USER_PASSWORD=demo-user-password');
        putenv('DEMO_STAFF_PASSWORD=demo-staff-password');

        $this->expectException(\RuntimeException::class);
        $this->expectExceptionMessage('ALLOW_DEMO_SEED');

        try {
            (new DatabaseSeeder)->run();
        } finally {
            $this->assertSame(0, User::count());
        }
    }

    public function test_demo_seeder_refuses_a_database_that_already_has_users(): void
    {
        User::factory()->create();

        $this->expectException(\RuntimeException::class);
        $this->expectExceptionMessage('already has users');

        (new DatabaseSeeder)->run();
    }

    public function test_demo_seeder_reuses_a_catalog_installed_by_seed_catalog(): void
    {
        Storage::fake('public');
        Http::fake(['placehold.co/*' => Http::response('png-bytes', 200)]);
        $this->artisan('eshop:seed-catalog')->assertSuccessful();
        $categories = Category::count();

        putenv('DEMO_USER_PASSWORD=demo-user-password');
        putenv('DEMO_STAFF_PASSWORD=demo-staff-password');
        (new DatabaseSeeder)->run();

        $this->assertSame($categories, Category::count(), 'the catalog must not be seeded twice');
        $this->assertSame(1, User::where('is_staff', true)->count());
    }

    public function test_relativize_media_urls_is_a_dry_run_by_default_and_only_touches_our_own_storage_links(): void
    {
        $category = Category::create(['name' => 'Bolts', 'slug' => 'bolts']);
        $stale = Product::create(['category_id' => $category->id, 'name' => 'A', 'slug' => 'a', 'description' => 'x', 'image_url' => 'http://203.0.113.10/storage/products/a.png']);
        $external = Product::create(['category_id' => $category->id, 'name' => 'B', 'slug' => 'b', 'description' => 'x', 'image_url' => 'https://cdn.example.org/storage/b.png']);
        $gallery = ProductImage::create(['product_id' => $stale->id, 'url' => 'http://localhost:8000/storage/products/a-1.png', 'alt' => 'A', 'sort_order' => 1]);

        $this->artisan('eshop:relativize-media-urls')->assertSuccessful();
        $this->assertSame('http://203.0.113.10/storage/products/a.png', $stale->fresh()->image_url, 'dry run must not write');

        $this->artisan('eshop:relativize-media-urls', ['--apply' => true])->assertSuccessful();

        $this->assertSame('/storage/products/a.png', $stale->fresh()->image_url);
        $this->assertSame('/storage/products/a-1.png', $gallery->fresh()->url);
        $this->assertSame('https://cdn.example.org/storage/b.png', $external->fresh()->image_url);

        $this->artisan('eshop:relativize-media-urls', ['--apply' => true])->assertSuccessful();
        $this->assertSame('/storage/products/a.png', $stale->fresh()->image_url, 'repeat runs are harmless');
        $this->assertSame(0, Order::count());
    }

    public function test_public_disk_url_can_be_made_host_independent(): void
    {
        config(['filesystems.disks.public.url' => '/storage']);

        $this->assertSame('/storage/products/x.png', Storage::disk('public')->url('products/x.png'));
    }
}
