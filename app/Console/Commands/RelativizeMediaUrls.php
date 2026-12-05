<?php

namespace App\Console\Commands;

use Illuminate\Console\Command;
use Illuminate\Support\Facades\DB;

/**
 * Repairs image URLs that were stored as absolute links to a host that no
 * longer serves them (typically the EC2 public IP at seed time, which
 * changes when the instance is stopped and started). Only links to this
 * app's own /storage path on an IP address, localhost or a host you name
 * with --host are rewritten to root-relative form; third-party image URLs
 * that an admin entered are left alone. Dry-run unless --apply is given.
 */
class RelativizeMediaUrls extends Command
{
    protected $signature = 'eshop:relativize-media-urls
        {--apply : Write the changes (default is a dry run)}
        {--host=* : Extra host names whose /storage links should be made relative}';

    protected $description = 'Rewrite stored absolute /storage image URLs to root-relative paths';

    private const TARGETS = [
        ['products', 'image_url'],
        ['product_images', 'url'],
    ];

    public function handle(): int
    {
        $apply = (bool) $this->option('apply');
        $extraHosts = array_map('strtolower', (array) $this->option('host'));
        $appHost = strtolower((string) parse_url((string) config('app.url'), PHP_URL_HOST));
        $total = 0;

        foreach (self::TARGETS as [$table, $column]) {
            $rows = DB::table($table)->where($column, 'like', '%/storage/%')->select(['id', $column])->get();
            $changes = [];

            foreach ($rows as $row) {
                $relative = $this->relativeFor((string) $row->{$column}, $appHost, $extraHosts);

                if ($relative !== null) {
                    $changes[$row->id] = $relative;
                }
            }

            $total += count($changes);
            $this->line(sprintf('%s.%s: %d of %d matching rows %s', $table, $column, count($changes), $rows->count(), $apply ? 'rewritten' : 'would be rewritten'));

            if (! $apply) {
                foreach (array_slice($changes, 0, 3, true) as $id => $relative) {
                    $this->line("  e.g. id {$id} -> {$relative}");
                }

                continue;
            }

            DB::transaction(function () use ($table, $column, $changes): void {
                foreach ($changes as $id => $relative) {
                    DB::table($table)->where('id', $id)->update([$column => $relative]);
                }
            });
        }

        if (! $apply && $total > 0) {
            $this->warn('Dry run only. Re-run with --apply to write these changes.');
        }

        return self::SUCCESS;
    }

    /**
     * @param  list<string>  $extraHosts
     */
    private function relativeFor(string $url, string $appHost, array $extraHosts): ?string
    {
        $parts = parse_url($url);

        if (! is_array($parts) || ! isset($parts['host'], $parts['path']) || ! str_starts_with($parts['path'], '/storage/')) {
            return null;
        }

        $host = strtolower($parts['host']);
        $ours = $host === 'localhost'
            || $host === $appHost
            || in_array($host, $extraHosts, true)
            || filter_var(trim($host, '[]'), FILTER_VALIDATE_IP) !== false;

        if (! $ours) {
            return null;
        }

        return $parts['path'].(isset($parts['query']) ? '?'.$parts['query'] : '');
    }
}
