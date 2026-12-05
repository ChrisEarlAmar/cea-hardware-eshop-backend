<?php

namespace App\Console\Commands;

use App\Models\Category;
use App\Models\Product;
use App\Models\ProductImage;
use Database\Seeders\CatalogSeeder;
use Illuminate\Console\Command;
use Illuminate\Support\Facades\DB;

/**
 * First-install catalog seeding, safe to run more than once.
 *
 * CatalogSeeder uses plain create() calls, so running it against a database
 * that already has a catalog would fail on the unique slugs (or, worse, add
 * a second copy under a different slug). This command only ever seeds an
 * empty catalog, does it in a single transaction so a failure leaves nothing
 * half-written, and never touches users, orders, carts or accounts.
 */
class SeedCatalog extends Command
{
    protected $signature = 'eshop:seed-catalog';

    protected $description = 'Seed the sample hardware catalog into an empty database (no accounts, no orders); does nothing if a catalog already exists';

    public function handle(): int
    {
        $categories = Category::query()->count();
        $products = Product::query()->count();

        if ($categories > 0 || $products > 0) {
            $this->info("Catalog already present ({$categories} categories, {$products} products); nothing was changed.");

            return self::SUCCESS;
        }

        DB::transaction(function (): void {
            app(CatalogSeeder::class)->setContainer($this->laravel)->setCommand($this)->__invoke();
        });

        $products = Product::query()->count();
        $withoutImage = Product::query()->whereNull('image_url')->count();
        $images = ProductImage::query()->count();

        $this->info('Seeded '.Category::query()->count()." categories and {$products} products ({$images} gallery images).");

        if ($withoutImage > 0) {
            // CatalogSeeder downloads placeholder images once, at seed time. A
            // network failure there is deliberately non-fatal, so surface it.
            $this->warn("{$withoutImage} products have no image because the placeholder download failed. The catalog is otherwise complete.");
        }

        return self::SUCCESS;
    }
}
