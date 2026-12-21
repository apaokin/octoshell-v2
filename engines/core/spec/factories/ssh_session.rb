# frozen_string_literal: true

FactoryBot.define do
  factory :ssh_session, class: 'Core::SshSession' do
    association :cluster
    sequence(:username) { |n| "sshuser#{n}" }
    sequence(:client_ip) { |n| "10.0.0.#{n}" }
    sequence(:client_port) { |n| 40_000 + n }
    auth_method { 'publickey' }
    started_at { 1.hour.ago }
    status { 'open' }
    reason { 'none' }

    trait :closed do
      status { 'closed' }
      reason { 'disconnect' }
      ended_at { started_at + 30.minutes }
    end

    trait :timeout do
      status { 'timeout' }
      reason { 'timeout' }
      ended_at { started_at + 2.minutes }
    end

    trait :reboot do
      status { 'reboot' }
      reason { 'reboot' }
      ended_at { started_at + 10.minutes }
    end
  end
end
