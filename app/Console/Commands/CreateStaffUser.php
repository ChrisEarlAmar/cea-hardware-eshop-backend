<?php

namespace App\Console\Commands;

use App\Models\User;
use Illuminate\Console\Command;
use Illuminate\Support\Facades\Validator;

/**
 * Creates the first (or an additional) staff account without relying on the
 * demo seeder, so a production database never needs a published demo admin.
 * It only ever creates: an existing account is never modified or promoted.
 */
class CreateStaffUser extends Command
{
    protected $signature = 'eshop:create-staff
        {email : Login email for the new staff account}
        {name : Display name}
        {--password-env=STAFF_PASSWORD : Name of an environment variable holding the password; prompts when it is not set}';

    protected $description = 'Create a staff (admin) account; refuses to touch an existing account';

    private const MIN_PASSWORD_LENGTH = 12;

    public function handle(): int
    {
        $email = strtolower(trim((string) $this->argument('email')));

        $validator = Validator::make(['email' => $email], ['email' => ['required', 'email', 'max:255']]);

        if ($validator->fails()) {
            $this->error('That is not a valid email address.');

            return self::FAILURE;
        }

        if (User::query()->where('email', $email)->exists()) {
            $this->error("An account for {$email} already exists; it was not modified.");

            return self::FAILURE;
        }

        $password = $this->resolvePassword();

        if ($password === null) {
            return self::FAILURE;
        }

        User::create([
            'name' => (string) $this->argument('name'),
            'email' => $email,
            'password' => $password,
            'is_staff' => true,
        ]);

        $this->info("Staff account created for {$email}.");

        return self::SUCCESS;
    }

    private function resolvePassword(): ?string
    {
        $fromEnv = env((string) $this->option('password-env'));

        if (is_string($fromEnv) && $fromEnv !== '') {
            $password = $fromEnv;
        } elseif ($this->input->isInteractive()) {
            $password = (string) $this->secret('Password (input is hidden)');

            if ($password !== (string) $this->secret('Repeat the password')) {
                $this->error('The passwords did not match.');

                return null;
            }
        } else {
            $this->error('No password supplied: set the '.$this->option('password-env').' environment variable or run interactively.');

            return null;
        }

        if (mb_strlen($password) < self::MIN_PASSWORD_LENGTH) {
            $this->error('The password must be at least '.self::MIN_PASSWORD_LENGTH.' characters.');

            return null;
        }

        return $password;
    }
}
