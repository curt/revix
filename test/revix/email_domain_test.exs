defmodule Revix.EmailDomainTest do
  use ExUnit.Case, async: true

  alias Revix.EmailDomain

  describe "deliverable?/1" do
    test "a domain with an MX record can receive mail" do
      assert EmailDomain.deliverable?("someone@example.com")
    end

    test "a null MX (RFC 7505) says the domain takes no mail" do
      refute EmailDomain.deliverable?("someone@null-mx.test")
      refute EmailDomain.deliverable?("someone@null-mx-dot.test")
    end

    test "without MX, an A or AAAA record is the implicit mail host" do
      assert EmailDomain.deliverable?("someone@a-only.test")
      assert EmailDomain.deliverable?("someone@aaaa-only.test")
    end

    test "a domain with no MX, A or AAAA records can't receive mail" do
      refute EmailDomain.deliverable?("someone@no-mx.test")
    end

    test "a domain that doesn't exist can't receive mail" do
      refute EmailDomain.deliverable?("someone@nxdomain.test")
    end

    test "after an empty MX answer, address lookups that fail count the same way" do
      refute EmailDomain.deliverable?("someone@a-nxdomain.test")
      assert EmailDomain.deliverable?("someone@a-timeout.test")
    end

    test "resolver errors other than nxdomain let the address through" do
      assert EmailDomain.deliverable?("someone@timeout.test")
      assert EmailDomain.deliverable?("someone@mx-timeout.test")
    end

    test "looks up the domain lowercased, without a trailing dot, after the last @" do
      refute EmailDomain.deliverable?("Some@One@NULL-MX.test.")
    end

    test "leaves addresses without a domain to the format check" do
      assert EmailDomain.deliverable?("no-at-sign")
      assert EmailDomain.deliverable?("someone@")
      refute_received {:email_domain_lookup, _domain, _type}
    end
  end
end
